# frozen_string_literal: true

require 'spec_helper'
require 'growthbook'
require 'json'

# Interleaving cases. The shared spec (cases.json) has none yet, so these are
# kept apart from it, as the Go SDK's corpus has them: the `interleave` and
# `teamDraft` sections, and the `reducePayload` cases about interleavings.
interleave_cases = JSON.parse(File.read(File.join(__dir__, 'interleave_cases.json')))

describe 'interleave cases' do
  # The sections below are the only ones run, so a new one must be added here
  it 'runs every section of interleave_cases.json' do
    expect(interleave_cases.keys).to contain_exactly('interleave', 'teamDraft', 'reducePayload')
  end

  describe 'teamDraft' do
    ranker_keys = %w[A B]

    interleave_cases['teamDraft'].each do |test_case|
      test_name, list_a, list_b, first_pickers, max_items, expected = test_case

      it test_name do
        lists = [list_a, list_b]
        ids = lists.map { |list| list.map { |item| Growthbook::Interleave.default_item_id(item) } }
        picks = Growthbook::Interleave.team_draft(ids[0], ids[1], max_items) do |round|
          first_pickers[round % first_pickers.length]
        end

        expect(picks.map { |ranker, index, _| lists[ranker][index] }).to eq(expected['items'])
        meta = picks.each_with_index.map do |(ranker, index, competitive), position|
          { 'itemId' => ids[ranker][index], 'variation' => ranker_keys[ranker], 'position' => position, 'competitive' => competitive }
        end
        expect(meta).to eq(expected['meta'])
      end
    end
  end

  describe 'interleave' do
    interleave_cases['interleave'].each do |test_case|
      test_name, env, opts, expected = test_case

      it test_name do
        exposures = []
        payload = env['payload']
        context = Growthbook::Context.new(
          features: payload['features'],
          interleavings: payload['interleavings'],
          attributes: env['attributes'] || {},
          enabled: env.key?('enabled') ? env['enabled'] : true,
          qa_mode: env['qaMode'],
          on_interleave_exposure: ->(exposure) { exposures << exposure }
        )
        lists = opts['lists']
        call = lambda do
          context.interleave(
            key: opts['key'],
            ranking_id: opts['rankingId'],
            max_items: opts['maxItems'],
            enabled: opts.key?('enabled') ? opts['enabled'] : true,
            fallback_config: opts['fallbackConfig']
          ) do |config|
            lists.fetch(config['list']) { raise KeyError, "no list #{config['list']}" }
          end
        end

        if expected['error']
          expect { call.call }.to raise_error(KeyError)
          expect(exposures).to be_empty
          next
        end

        res = call.call
        expect(res.result).to eq(expected['result'])
        expect(res.in_experiment?).to eq(expected['inExperiment'])
        expect(res.variation).to eq(expected['variation'])
        expect(res.tracking_props).to eq(expected['trackingProps'])
        expect(res.ranking_id).to eq(opts['rankingId'])

        if expected['exposure'].nil?
          expect(exposures).to be_empty
        else
          expect(exposures.length).to eq(1)
          expect(exposures[0]['timestamp']).to be_positive
          expect(exposures[0].reject { |k, _| k == 'timestamp' }).to eq(expected['exposure'].reject { |k, _| k == 'timestamp' })
        end
      end
    end
  end

  describe 'reducePayload' do
    interleave_cases['reducePayload'].each do |test_case|
      test_name, input, expected = test_case

      it test_name do
        attributes = (input['globalAttributes'] || {}).merge(input['attributes'] || {})
        result = Growthbook.reduce_payload(
          input['payload'],
          attributes: attributes,
          include: input['include'] || {},
          exclude: input['exclude'] || {},
          prerequisites: input['prerequisites'] || 'keep'
        )
        expect(result).to eq(expected)
      end
    end
  end
end
