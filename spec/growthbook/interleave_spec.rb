# frozen_string_literal: true

require_relative '../spec_helper'
require 'growthbook'
require 'json'
require 'timeout'

RSpec.describe 'Growthbook::Context#interleave' do
  let(:features) do
    {
      '$interleave:search' => {
        'defaultValue' => 'popular',
        'rules'        => [{ 'id' => '$interleave:search', 'force' => { 'interleave' => true }, 'coverage' => 1, 'hashAttribute' => 'id', 'seed' => 'search-seed', 'hashVersion' => 2 }]
      }
    }
  end
  let(:interleavings) do
    {
      'search' => {
        'trackingKey'   => 'search-tk',
        'hashAttribute' => 'id',
        'seed'          => 'search-seed',
        'variations'    => [{ 'key' => 'popular', 'config' => { 'list' => 'popular' } }, { 'key' => 'buyers-pick', 'config' => { 'list' => 'buyers' } }]
      }
    }
  end
  let(:lists) { { 'popular' => %w[a b c d e], 'buyers' => %w[a x c y z], 'fallback' => %w[f1 f2] } }
  let(:exposures) { [] }
  let(:context) do
    Growthbook::Context.new(features: features, interleavings: interleavings, attributes: { id: 'u1' }, on_interleave_exposure: ->(exposure) { exposures << exposure })
  end

  def key
    'search'
  end

  def decryption_key
    'BhB1wORFmZLTDjbvstvS8w=='
  end

  def interleave(**opts, &block)
    block ||= ->(config) { lists.fetch(config['list']) }
    context.interleave(key: key, fallback_config: { 'list' => 'fallback' }, ranking_id: 'r1', **opts, &block)
  end

  it 'interleaves both lists and reports one exposure' do
    res = interleave

    expect(res.result).to eq(%w[a b x c d y e z])
    expect(res.in_experiment?).to be(true)
    expect(res.in_experiment).to be(true)
    expect(res.reason).to be_nil
    expect(res.variation).to be_nil
    expect(exposures.length).to eq(1)
    expect(exposures[0]).to include('experimentId' => 'search-tk', 'rankingId' => 'r1', 'hashAttribute' => 'id', 'hashValue' => 'u1')
  end

  it 'replays the same list for the same ranking id' do
    first = interleave.result
    second = interleave.result

    expect(first).to eq(second)
  end

  it 'gives the properties for engagement events' do
    expect(interleave.event_properties('x')).to eq('item_id' => 'x', 'experiment_id' => 'search-tk', 'ranking_id' => 'r1')
  end

  it 'gives only the item id for engagement events when not interleaved' do
    expect(interleave(enabled: false).event_properties(:x)).to eq('item_id' => 'x')
  end

  it 'defaults the ranking id to a UUID' do
    res = context.interleave(key: key, fallback_config: {}) { |config| lists.fetch(config['list']) }

    expect(res.ranking_id).to match(/\A\h{8}-\h{4}-4\h{3}-[89ab]\h{3}-\h{12}\z/)
    expect(exposures[0]['rankingId']).to eq(res.ranking_id)
  end

  it 'needs a block' do
    expect { context.interleave(key: key, fallback_config: {}) }.to raise_error(ArgumentError)
  end

  it 'passes each ranker a copy of its config' do
    interleave do |config|
      list = lists.fetch(config['list'])
      config['list'] = 'changed'
      list
    end

    expect(context.interleavings['search']['variations'][0]['config']).to eq('list' => 'popular')
  end

  it 'accepts interleavings with symbol keys' do
    context.interleavings = JSON.parse(JSON.generate(interleavings), symbolize_names: true)

    expect(interleave.in_experiment?).to be(true)
  end

  describe 'reasons' do
    it 'is :disabled when the call disables it' do
      res = interleave(enabled: false)

      expect([res.reason, res.variation, res.result]).to eq([:disabled, 'popular', lists['popular']])
    end

    it 'interleaves when enabled is nil' do
      expect(interleave(enabled: nil).in_experiment?).to be(true)
    end

    it 'is :disabled in QA mode' do
      context.qa_mode = true

      expect(interleave.reason).to eq(:disabled)
    end

    it 'is :no_experiment for an unknown key and serves the fallback config' do
      res = interleave(key: 'nope')

      expect([res.reason, res.variation, res.result]).to eq([:no_experiment, nil, lists['fallback']])
    end

    it 'is :not_targeted when the flag does not interleave' do
      features['$interleave:search']['rules'][0]['condition'] = { 'country' => 'nowhere' }

      expect(interleave.reason).to eq(:not_targeted)
    end

    it 'is :no_hash_attribute without the hash attribute' do
      context.attributes = {}

      expect(interleave.reason).to eq(:no_hash_attribute)
      expect(exposures).to be_empty
    end

    it 'is :ranker_failed when the second ranker raises' do
      res = nil
      expect do
        res = interleave { |config| config['list'] == 'buyers' ? raise('boom') : lists.fetch(config['list']) }
      end.to output(/raised RuntimeError, serving the first ranker/).to_stderr

      expect([res.reason, res.variation, res.result]).to eq([:ranker_failed, 'popular', lists['popular']])
      expect(exposures).to be_empty
    end

    it 'is :ranker_failed when the second ranker returns something other than an Array' do
      res = nil
      expect { res = interleave { |config| config['list'] == 'buyers' ? nil : lists.fetch(config['list']) } }.to output(/TypeError/).to_stderr

      expect(res.reason).to eq(:ranker_failed)
    end

    it 'is :no_item_id when an item has no id' do
      res = nil
      expect { res = interleave(get_item_id: ->(item) { item == 'x' ? nil : item }) }.to output(/needs an id/).to_stderr

      expect([res.reason, res.result]).to eq([:no_item_id, lists['popular']])
    end
  end

  it 'raises what the first ranker raised' do
    expect { interleave { |config| config['list'] == 'popular' ? raise(IOError) : [] } }.to raise_error(IOError)
  end

  it 'raises when the first ranker returns something other than an Array' do
    expect { interleave { |_config| 'abc' } }.to raise_error(TypeError, /must return an Array/)
  end

  describe 'item ids' do
    it 'reads :id from a hash' do
      lists.replace('popular' => [{ id: 'a' }, { id: 'b' }], 'buyers' => [{ id: 'c' }, { id: 'a' }])

      expect(interleave.result).to eq([{ id: 'a' }, { id: 'c' }, { id: 'b' }])
    end

    it 'calls #id on an object' do
      item = Struct.new(:id, :name)
      a = item.new('a', 'A')
      b = item.new('b', 'B')
      c = item.new('c', 'C')
      lists.replace('popular' => [a, b], 'buyers' => [c, a])

      expect(interleave.result).to eq([a, c, b])
      expect(exposures[0]['items'].map { |i| i['itemId'] }).to eq(%w[a c b])
    end

    it 'formats the ids get_item_id returns like JavaScript' do
      lists.replace('popular' => [{ 'n' => 1.0 }], 'buyers' => [{ 'n' => 2 }])

      interleave(get_item_id: ->(i) { i['n'] })
      expect(exposures[0]['items'].map { |i| i['itemId'] }.sort).to eq(%w[1 2])
    end

    it 'writes integer ids exactly, so 64-bit ids stay distinct' do
      big = 2**53
      lists.replace('popular' => [big, big + 1], 'buyers' => [big + 1, big])

      expect(interleave.result).to contain_exactly(big, big + 1)
      expect(exposures[0]['items'].map { |i| i['itemId'] }).to contain_exactly('9007199254740992', '9007199254740993')
      expect(Growthbook::Interleave.default_item_id({ 'id' => big + 1 })).to eq('9007199254740993')
    end

    it 'has no default id for other values' do
      expect([true, nil, [1], { 'id' => { 'x' => 1 } }, Object.new].map { |v| Growthbook::Interleave.default_item_id(v) }).to all(eq(''))
    end
  end

  describe 'hash values' do
    it 'are written like JavaScript String()' do
      values = [nil, false, true, 0, 0.0, Float::NAN, '', 'u', 2.0, { 'a' => 1 }, [1, nil, 'b']]

      expect(values.map { |v| Growthbook::Interleave.hash_value(v) }).to eq(
        [['', false], ['', false], ['true', true], ['0', false], ['0', false], ['NaN', false],
         ['', false], ['u', true], ['2', true], ['[object Object]', true], ['1,,b', true]]
      )
    end
  end

  describe 'max_items' do
    it 'caps the draft' do
      expect(interleave(max_items: 3).result.length).to eq(3)
    end

    it 'means no cap when zero' do
      expect(interleave(max_items: 0).result.length).to eq(8)
    end
  end

  describe 'parallel' do
    it 'gives the same list as a sequential call' do
      expect(interleave(parallel: true).result).to eq(interleave.result)
    end

    it 'fetches the second list on another thread' do
      threads = []
      interleave(parallel: true) do |config|
        threads << Thread.current
        lists.fetch(config['list'])
      end

      expect(threads.uniq.length).to eq(2)
      expect(threads).to include(Thread.current)
    end

    it 'serves the first ranker when the second raises' do
      res = nil
      expect do
        res = interleave(parallel: true) { |config| config['list'] == 'buyers' ? raise('boom') : lists.fetch(config['list']) }
      end.to output(/RuntimeError/).to_stderr

      expect(res.reason).to eq(:ranker_failed)
    end

    it 'stops the second ranker instead of waiting when the first raises' do
      finished = false
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect do
        interleave(parallel: true) do |config|
          raise IOError if config['list'] == 'popular'

          sleep 1
          finished = true
          []
        end
      end.to raise_error(IOError)

      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 0.5
      expect(finished).to be(false)
    end

    it 'does not outlast a timeout around the call' do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect do
        Timeout.timeout(0.1) do
          interleave(parallel: true) do |_config|
            sleep 1
            []
          end
        end
      end.to raise_error(Timeout::Error)

      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 0.5
    end

    it 'prints nothing extra when the second ranker raises a non-StandardError' do
      expect do
        expect { interleave(parallel: true) { |config| config['list'] == 'buyers' ? raise(NotImplementedError) : [] } }.to raise_error(NotImplementedError)
      end.not_to output.to_stderr
    end
  end

  describe 'exposure callback' do
    it 'calls on_interleave_exposure on a callback object' do
      klass = Class.new(Growthbook::InterleaveExposureCallback) do
        attr_reader :seen

        def on_interleave_exposure(exposure)
          (@seen ||= []) << exposure
        end
      end
      context.on_interleave_exposure = klass.new
      interleave

      expect(context.on_interleave_exposure.seen.length).to eq(1)
    end

    it 'does not break serving when it raises' do
      context.on_interleave_exposure = ->(_e) { raise 'boom' }
      res = nil

      expect { res = interleave }.to output(/exposure callback raised RuntimeError/).to_stderr
      expect(res.in_experiment?).to be(true)
    end

    it 'warns once when there is none' do
      Growthbook::Interleave::Runner.instance_variable_set(:@warned_no_consumer, nil)
      context.on_interleave_exposure = nil

      expect { interleave }.to output(/not being recorded/).to_stderr
      expect { interleave }.not_to output.to_stderr
    end

    it 'does nothing with the base class' do
      context.on_interleave_exposure = Growthbook::InterleaveExposureCallback.new

      expect(interleave.in_experiment?).to be(true)
    end
  end

  describe '#interleave_rankers' do
    it 'gives every interleaving that can run, control first' do
      expect(context.interleave_rankers).to eq(
        'search' => [Growthbook::InterleaveRanker.new('popular', { 'list' => 'popular' }), Growthbook::InterleaveRanker.new('buyers-pick', { 'list' => 'buyers' })]
      )
    end

    it 'leaves out an interleaving without its flag or without two rankers' do
      context.interleavings = interleavings.merge(
        'feed'  => interleavings['search'],
        'other' => { 'variations' => [{ 'key' => 'a' }] }
      )

      expect(context.interleave_rankers.keys).to eq(['search'])
      expect(context.interleave_rankers_for_key('feed')).to eq([])
      expect(context.interleave_rankers_for_key('missing')).to eq([])
    end

    it 'gives copies of the configs' do
      context.interleave_rankers_for_key(key)[0].config['list'] = 'changed'

      expect(context.interleave_rankers_for_key(key)[0].config).to eq('list' => 'popular')
    end

    it 'copies nested configs deeply' do
      config = { 'boosts' => [{ 'field' => 'title' }], 'model' => 'v2' }
      copy = Growthbook::Interleave.deep_copy(config)
      copy['boosts'][0]['field'] << '!'
      copy['model'] << '!'

      expect(config).to eq('boosts' => [{ 'field' => 'title' }], 'model' => 'v2')
    end

    it 'compares rankers by value' do
      a = Growthbook::InterleaveRanker.new('k', { 'x' => 1 })

      expect(a).to eql(Growthbook::InterleaveRanker.new('k', { 'x' => 1 }))
      expect(a.hash).to eq(Growthbook::InterleaveRanker.new('k', { 'x' => 1 }).hash)
      expect(a).not_to eq('k')
    end
  end

  describe 'encrypted interleavings' do
    def encrypt(text)
      iv = 'a' * 16
      cipher = OpenSSL::Cipher.new('aes-128-cbc').encrypt
      cipher.key = Base64.decode64(decryption_key)
      cipher.iv = iv
      "#{Base64.strict_encode64(iv)}.#{Base64.strict_encode64(cipher.update(text) + cipher.final)}"
    end

    it 'decrypts them in the context' do
      ctx = Growthbook::Context.new(features: features, decryption_key: decryption_key, encrypted_interleavings: encrypt(JSON.generate(interleavings)))

      expect(ctx.interleavings).to eq(interleavings)
    end

    it 'ignores them with a warning when they do not decrypt to JSON' do
      ctx = nil
      expect do
        ctx = Growthbook::Context.new(features: features, decryption_key: decryption_key, encrypted_interleavings: encrypt('not json'))
      end.to output(/could not decrypt the interleavings/).to_stderr

      expect(ctx.interleavings).to eq({})
    end

    it 'warns and gives no interleavings when they do not decrypt' do
      ctx = nil
      expect do
        ctx = Growthbook::Context.new(features: features, decryption_key: decryption_key, encrypted_interleavings: 'bad')
      end.to output(/check the decryption key/).to_stderr

      expect(ctx.interleavings).to eq({})
    end

    it 'warns without a decryption key' do
      expect do
        Growthbook::Context.new(features: features, encrypted_interleavings: encrypt(JSON.generate(interleavings)))
      end.to output(/check the decryption key/).to_stderr
    end

    it 'keeps the plain interleavings when the encrypted ones do not decrypt' do
      ctx = nil
      expect do
        ctx = Growthbook::Context.new(features: features, interleavings: interleavings, decryption_key: decryption_key, encrypted_interleavings: encrypt('[1]'))
      end.to output(/could not decrypt/).to_stderr

      expect(ctx.interleavings).to eq(interleavings)
    end

    describe Growthbook::FeatureRepository do
      def endpoint
        'https://cdn.growthbook.io/api/features/sdk-test'
      end

      def features_json
        { 'flag' => { 'defaultValue' => true } }
      end

      def fetch(body, decryption_key: nil)
        stub_request(:get, endpoint).to_return(status: 200, body: JSON.generate(body))
        repository = described_class.new(endpoint: endpoint, decryption_key: decryption_key)
        repository.fetch
        repository
      end

      it 'keeps plain interleavings' do
        expect(fetch({ 'features' => features_json, 'interleavings' => interleavings }).interleavings_json).to eq(interleavings)
      end

      it 'has none when the payload has none' do
        expect(fetch({ 'features' => features_json }).interleavings_json).to eq({})
      end

      it 'decrypts encrypted interleavings' do
        body = { 'encryptedFeatures' => encrypt(JSON.generate(features_json)), 'encryptedInterleavings' => encrypt(JSON.generate(interleavings)) }

        expect(fetch(body, decryption_key: decryption_key).interleavings_json).to eq(interleavings)
      end

      it 'keeps the features when the interleavings do not decrypt' do
        body = { 'encryptedFeatures' => encrypt(JSON.generate(features_json)), 'encryptedInterleavings' => encrypt('not json') }
        repository = fetch(body, decryption_key: decryption_key)

        expect(repository.features_json).to eq(features_json)
        expect(repository.interleavings_json).to eq({})
      end

      it 'falls back to plain interleavings next to encrypted features' do
        body = { 'encryptedFeatures' => encrypt(JSON.generate(features_json)), 'interleavings' => interleavings }

        expect(fetch(body, decryption_key: decryption_key).interleavings_json).to eq(interleavings)
      end
    end
  end
end
