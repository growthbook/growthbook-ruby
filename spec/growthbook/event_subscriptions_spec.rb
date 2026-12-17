# frozen_string_literal: true

require_relative '../spec_helper'
require 'growthbook'

describe 'Growthbook::Context#_subscribe_events' do
  let(:events) { [] }
  let(:subscriber) { ->(name, properties, user_context) { events << [name, properties, user_context] } }
  let(:gb) { Growthbook::Context.new(attributes: { 'id' => 'user-123' }, features: features, url: 'https://example.test/page') }

  def features
    { 'flag' => { 'defaultValue' => true } }
  end

  def event_names
    events.map(&:first)
  end

  it 'receives Feature Evaluated, Experiment Viewed and custom events with the user context' do
    gb._subscribe_events(subscriber)

    gb.on?('flag')
    gb.run(Growthbook::InlineExperiment.new(key: 'exp-1', variations: %w[a b]))
    gb.log_event('Checkout Started', { 'step' => 1 })

    expect(event_names).to eq(['Feature Evaluated', 'Experiment Viewed', 'Checkout Started'])
    expect(events.last).to eq(['Checkout Started', { 'step' => 1 }, { attributes: { 'id' => 'user-123' }, url: 'https://example.test/page' }])
  end

  it 'accepts a block' do
    gb._subscribe_events { |name, _properties, _user_context| events << [name] }
    gb.on?('flag')

    expect(event_names).to eq(['Feature Evaluated'])
  end

  it 'requires something that responds to call' do
    expect { gb._subscribe_events }.to raise_error(ArgumentError, /must respond to #call/)
    expect { gb._subscribe_events(Object.new) }.to raise_error(ArgumentError, /must respond to #call/)
  end

  it 'refuses a subscriber and a block together' do
    expect { gb._subscribe_events(subscriber) { |*| nil } }.to raise_error(ArgumentError, /not both/)
  end

  it 'gets Feature Evaluated once per feature until its value changes' do
    gb._subscribe_events(subscriber)

    3.times { gb.on?('flag') }
    gb.features = { 'flag' => { 'defaultValue' => false } }
    gb.on?('flag')

    expect(events.map { |_, properties, _| properties['value'] }).to eq([true, false])
  end

  it 'does not get forced feature values' do
    gb._subscribe_events(subscriber)
    gb.forced_features = { 'flag' => false }

    gb.on?('flag')

    expect(events).to be_empty
  end

  it 'keeps a subscriber only once' do
    gb._subscribe_events(subscriber)
    gb._subscribe_events(subscriber)

    gb.log_event('Page Viewed')

    expect(event_names).to eq(['Page Viewed'])
  end

  it 'does not let a repeated subscription remove the existing one' do
    gb._subscribe_events(subscriber)
    gb._subscribe_events(subscriber).call

    gb.log_event('Page Viewed')

    expect(event_names).to eq(['Page Viewed'])
  end

  it 'lets a subscriber unsubscribe while an event is delivered' do
    unsubscribe = nil
    unsubscribe = gb._subscribe_events do |name, _properties, _user_context|
      events << [name]
      unsubscribe.call
    end
    gb._subscribe_events(subscriber)

    gb.log_event('Page Viewed')
    gb.log_event('Page Left')

    expect(event_names).to eq(['Page Viewed', 'Page Viewed', 'Page Left'])
  end

  it 'stops after unsubscribing' do
    unsubscribe = gb._subscribe_events(subscriber)
    gb.log_event('Page Viewed')

    expect(unsubscribe.call).to be_nil
    gb.log_event('Page Left')

    expect(event_names).to eq(['Page Viewed'])
  end

  describe 'alongside the event logger' do
    let(:logged) { [] }
    let(:event_logger) { ->(name, _properties, _user_context) { logged << name } }

    it 'leaves the event logger in place' do
      gb.event_logger = event_logger
      gb._subscribe_events(subscriber)

      gb.on?('flag')
      gb.log_event('Page Viewed')

      expect(logged).to eq(['Feature Evaluated', 'Page Viewed'])
      expect(event_names).to eq(['Feature Evaluated', 'Page Viewed'])
    end

    it 'keeps receiving events when the event logger is set later' do
      gb._subscribe_events(subscriber)
      gb.event_logger = event_logger

      gb.log_event('Page Viewed')

      expect(logged).to eq(['Page Viewed'])
      expect(event_names).to eq(['Page Viewed'])
    end

    it 'delivers to subscribers before the event logger' do
      order = []
      gb.event_logger = ->(*) { order << :logger }
      gb._subscribe_events { |*| order << :subscriber }

      gb.log_event('Page Viewed')

      expect(order).to eq(%i[subscriber logger])
    end

    it 'gives a subscriber a copy, so its changes do not reach the event logger' do
      received = []
      gb.event_logger = ->(_name, properties, user_context) { received << [properties, user_context] }
      gb._subscribe_events do |_name, properties, user_context|
        properties['step'] = 2
        user_context[:attributes]['id'] = 'someone-else'
      end

      gb.log_event('Checkout Started', { 'step' => 1 })

      expect(received).to eq([[{ 'step' => 1 }, { attributes: { 'id' => 'user-123' }, url: 'https://example.test/page' }]])
    end
  end

  describe 'a subscriber that raises' do
    let(:failing) { ->(*) { raise StandardError, 'subscriber down' } }

    it 'does not break evaluation or the other receivers' do
      gb._subscribe_events(failing)
      gb._subscribe_events(subscriber)

      expect { expect(gb.on?('flag')).to be(true) }.to output(/event subscriber raised/).to_stderr
      expect(event_names).to eq(['Feature Evaluated'])
    end

    it 'is reported by log_event' do
      gb._subscribe_events(failing)

      expect { gb.log_event('Page Viewed') }.to output(/event subscriber raised: StandardError: subscriber down/).to_stderr
    end

    it 'is reported during evaluation too, unlike the event logger' do
      gb.event_logger = failing
      gb._subscribe_events(->(*) { raise StandardError, 'plugin down' })

      expect { gb.on?('flag') }.to output("GrowthBook event subscriber raised: StandardError: plugin down\n").to_stderr
    end

    it 'is labelled correctly when the event logger is replaced while the event is delivered' do
      gb.event_logger = failing
      gb._subscribe_events { |*| gb.event_logger = ->(*) {} }

      expect { gb.log_event('Page Viewed') }.to output(/event logger raised: StandardError: subscriber down/).to_stderr
    end
  end

  describe 'a user context' do
    let(:gb) { Growthbook::Context.new(attributes: { 'id' => 'user-123', 'company' => { 'plan' => 'pro', 'tags' => ['a'] } }, features: features) }

    it 'is a deep copy, so nested changes reach neither the context nor the next receiver' do
      received = []
      gb.event_logger = ->(_name, _properties, user_context) { received << user_context[:attributes] }
      gb._subscribe_events do |_name, _properties, user_context|
        user_context[:attributes]['company']['plan'] = 'free'
        user_context[:attributes]['company']['tags'] << 'b'
      end

      gb.log_event('Page Viewed')

      expect(received).to eq([{ 'id' => 'user-123', 'company' => { 'plan' => 'pro', 'tags' => ['a'] } }])
      expect(gb.attributes['company']).to eq('plan' => 'pro', 'tags' => ['a'])
    end
  end

  describe '#log_event' do
    it 'does not warn about a missing event logger when a subscriber gets the event' do
      gb._subscribe_events(subscriber)

      expect { gb.log_event('Page Viewed') }.not_to output.to_stderr
      expect(event_names).to eq(['Page Viewed'])
    end

    it 'warns about an event logger that cannot be called, even when a subscriber gets the event' do
      gb.event_logger = Object.new
      gb._subscribe_events(subscriber)

      expect { gb.log_event('Page Viewed') }.to output("GrowthBook event logger must respond to #call\n").to_stderr
      expect(event_names).to eq(['Page Viewed'])
    end

    it 'warns once about an event logger that cannot be called when nothing else gets the event' do
      gb.event_logger = Object.new

      expect { gb.log_event('Page Viewed') }.to output("GrowthBook event logger must respond to #call\n").to_stderr
    end
  end

  describe 'after #destroy' do
    it 'removes the subscribers' do
      gb._subscribe_events(subscriber)
      gb.destroy

      gb.on?('flag')

      expect(events).to be_empty
    end

    it 'ignores new subscribers with a warning' do
      gb.destroy

      expect { gb._subscribe_events(subscriber) }.to output(/Cannot subscribe to events of destroyed/).to_stderr
      gb.on?('flag')

      expect(events).to be_empty
    end

    it 'stops the delivery to the remaining subscribers when a receiver destroys the context' do
      logged = []
      gb.event_logger = ->(name, _properties, _user_context) { logged << name }
      gb._subscribe_events { |*| gb.destroy }
      gb._subscribe_events(subscriber)

      gb.log_event('Page Viewed')

      expect(events).to be_empty
      expect(logged).to eq(['Page Viewed'])
    end

    it 'still sends events to the event logger' do
      logged = []
      gb.event_logger = ->(name, _properties, _user_context) { logged << name }
      gb._subscribe_events(subscriber)
      gb.destroy

      gb.on?('flag')

      expect(logged).to eq(['Feature Evaluated'])
      expect(events).to be_empty
    end
  end
end
