# frozen_string_literal: true

require_relative '../spec_helper'
require 'growthbook'
require 'json'

RSpec.describe Growthbook::FeatureRepository do
  describe '.initialize' do
    subject do
      described_class.new(
        endpoint: 'https://cdn.growthbook.io/api/features/key-abc123',
        decryption_key: nil
      )
    end

    its(:endpoint) { is_expected.to eq('https://cdn.growthbook.io/api/features/key-abc123') }
    its(:decryption_key) { is_expected.to be_nil }

    context 'when provided a decryption key' do
      subject do
        described_class.new(
          endpoint: 'https://cdn.growthbook.io/api/features/key-abc123',
          decryption_key: 'some-key'
        )
      end

      its(:endpoint) { is_expected.to eq('https://cdn.growthbook.io/api/features/key-abc123') }
      its(:decryption_key) { is_expected.to eq('some-key') }
    end
  end

  describe '#fetch' do
    context 'when not using a decryption key' do
      subject(:fetch_response) do
        described_class.new(
          endpoint: endpoint,
          decryption_key: nil
        ).fetch
      end

      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-acme-donuts' }
      let(:json_response) do
        <<~JSON
          {
            "status": 200,
            "features": {
              "banner_text": {
                "defaultValue": "Welcome to Acme Donuts!",
                "rules": [
                  {
                    "condition": { "country": "france" },
                    "force": "Bienvenue au Beignets Acme !"
                  },
                  {
                    "condition": { "country": "spain" },
                    "force": "¡Bienvenidos y bienvenidas a Donas Acme!"
                  }
                ]
              },
              "dark_mode": {
                "defaultValue": false,
                "rules": [
                  {
                    "condition": { "loggedIn": true },
                    "force": true,
                    "coverage": 0.5,
                    "hashAttribute": "id"
                  }
                ]
              },
              "donut_price": {
                "defaultValue": 2.5,
                "rules": [{ "condition": { "employee": true }, "force": 0 }]
              },
              "meal_overrides_gluten_free": {
                "defaultValue": {
                  "meal_type": "standard",
                  "dessert": "Strawberry Cheesecake"
                },
                "rules": [
                  {
                    "condition": {
                      "dietaryRestrictions": { "$elemMatch": { "$eq": "gluten_free" } }
                    },
                    "force": { "meal_type": "gf", "dessert": "French Vanilla Ice Cream" }
                  }
                ]
              }
            },
            "dateUpdated": "2023-04-03T07:35:12.621Z"
          }
        JSON
      end

      before do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: json_response, headers: {})
      end

      it 'returns parsed JSON from the response features' do
        expect(fetch_response['banner_text']['defaultValue']).to eq('Welcome to Acme Donuts!')
      end

      context 'when provided a misconfigured URL' do
        subject(:fetch_response) do
          described_class.new(
            endpoint: endpoint,
            decryption_key: nil
          ).fetch
        end

        let(:endpoint) { 'hello! this is not a URL' }

        it { is_expected.to be_nil }
      end

      context 'when the network request fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 500, body: '💥 Boom!', headers: {})
        end

        it { is_expected.to be_nil }
      end

      context 'when the parsing fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 200, body: '🤨 some unparsable response', headers: {})
        end

        it { is_expected.to be_nil }
      end
    end

    context 'when provided a decryption key' do
      subject(:fetch_response) do
        described_class.new(
          endpoint: endpoint,
          decryption_key: 'BhB1wORFmZLTDjbvstvS8w=='
        ).fetch
      end

      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-862b5mHcP9XPugqD' }
      let(:json_response) do
        <<~JSON
          {
            "status": 200,
            "features": {},
            "dateUpdated": "2023-04-03T16:09:00.800Z",
            "encryptedFeatures": "Utj/Xwn7YaTXX8vHosRFQg==.yYuNdFoTv1aebOyhC7lTUpNSUW9toE4nSTMATKaT3mGwrzUUMrGg/3uJ0edpxRdoZcAD778+eDBlT9+i/wc+eMzBTK9KkEWSZG/hljlZjRP8zVbfggm/yy1E87xsGl1JnSkQ+iRyMTsrdEvvo2AkoQqFbmEOvOklcYAIZTMaYsgCOi+9BRbI1s6HLpI/kCE4kcuhePY0b20oWrpDL++wDQ=="
          }
        JSON
      end

      before do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: json_response, headers: {})
      end

      it 'returns decrypted parsed JSON from the response encryptedFeatures' do
        expect(fetch_response['greeting']['rules'][0]).to eq(
          {
            'condition' => { 'country' => 'france' },
            'force'     => 'bonjour'
          }
        )
      end

      context 'when the network request fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 500, body: '💥 Boom!', headers: {})
        end

        it { is_expected.to be_nil }
      end

      context 'when the parsing fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 200, body: '🤨 some unparsable response', headers: {})
        end

        it { is_expected.to be_nil }
      end

      context 'when the decryption fails' do
        let(:json_response) do
          <<~JSON
            {
              "status": 200,
              "features": {},
              "dateUpdated": "2023-04-03T16:09:00.800Z",
              "encryptedFeatures": "Utj/Xwn7YaTXX8vHosRFQg==.yYuNdFoTv1aebOyh_NOPE_NOPE_NOPE_4nSTMATKaT3mGwrzUUMrGg/3uJ0edpxRdoZcAD778+eDBlT9+i/wc+eMzBTK9KkEWSZG/hljlZjRP8zVbfggm/yy1E87xsGl1JnSkQ+iRyMTsrdEvvo2AkoQqFbmEOvOklcYAIZTMaYsgCOi+9BRbI1s6HLpI/kCE4kcuhePY0b20oWrpDL++wDQ=="
            }
          JSON
        end

        it { is_expected.to be_nil }
      end
    end
  end

  describe '#fetch!' do
    context 'when provided a misconfigured URL' do
      subject(:fetch_response) do
        described_class.new(
          endpoint: endpoint,
          decryption_key: nil
        ).fetch!
      end

      let(:endpoint) { 'hello! this is not a URL' }

      it 'raises a FeatureFetchError' do
        expect { fetch_response }.to raise_error Growthbook::FeatureRepository::FeatureFetchError
      end
    end

    context 'when not using a decryption key' do
      subject(:fetch_response) do
        described_class.new(
          endpoint: endpoint,
          decryption_key: nil
        ).fetch!
      end

      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-acme-donuts' }
      let(:json_response) do
        <<~JSON
          {
            "status": 200,
            "features": {
              "banner_text": {
                "defaultValue": "Welcome to Acme Donuts!",
                "rules": [
                  {
                    "condition": { "country": "france" },
                    "force": "Bienvenue au Beignets Acme !"
                  },
                  {
                    "condition": { "country": "spain" },
                    "force": "¡Bienvenidos y bienvenidas a Donas Acme!"
                  }
                ]
              },
              "dark_mode": {
                "defaultValue": false,
                "rules": [
                  {
                    "condition": { "loggedIn": true },
                    "force": true,
                    "coverage": 0.5,
                    "hashAttribute": "id"
                  }
                ]
              },
              "donut_price": {
                "defaultValue": 2.5,
                "rules": [{ "condition": { "employee": true }, "force": 0 }]
              },
              "meal_overrides_gluten_free": {
                "defaultValue": {
                  "meal_type": "standard",
                  "dessert": "Strawberry Cheesecake"
                },
                "rules": [
                  {
                    "condition": {
                      "dietaryRestrictions": { "$elemMatch": { "$eq": "gluten_free" } }
                    },
                    "force": { "meal_type": "gf", "dessert": "French Vanilla Ice Cream" }
                  }
                ]
              }
            },
            "dateUpdated": "2023-04-03T07:35:12.621Z"
          }
        JSON
      end

      before do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: json_response, headers: {})
      end

      it 'returns parsed JSON from the response features' do
        expect(fetch_response['banner_text']['defaultValue']).to eq('Welcome to Acme Donuts!')
      end

      context 'when the network request fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 500, body: '💥 Boom!', headers: {})
        end

        it 'raises a FeatureFetchError' do
          expect { fetch_response }.to raise_error Growthbook::FeatureRepository::FeatureFetchError
        end
      end

      context 'when the parsing fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 200, body: '🤨 some unparsable response', headers: {})
        end

        it 'raises a FeatureParseError' do
          expect { fetch_response }.to raise_error Growthbook::FeatureRepository::FeatureParseError
        end
      end
    end

    context 'when provided a decryption key' do
      subject(:fetch_response) do
        described_class.new(
          endpoint: endpoint,
          decryption_key: 'BhB1wORFmZLTDjbvstvS8w=='
        ).fetch!
      end

      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-862b5mHcP9XPugqD' }
      let(:json_response) do
        <<~JSON
          {
            "status": 200,
            "features": {},
            "dateUpdated": "2023-04-03T16:09:00.800Z",
            "encryptedFeatures": "Utj/Xwn7YaTXX8vHosRFQg==.yYuNdFoTv1aebOyhC7lTUpNSUW9toE4nSTMATKaT3mGwrzUUMrGg/3uJ0edpxRdoZcAD778+eDBlT9+i/wc+eMzBTK9KkEWSZG/hljlZjRP8zVbfggm/yy1E87xsGl1JnSkQ+iRyMTsrdEvvo2AkoQqFbmEOvOklcYAIZTMaYsgCOi+9BRbI1s6HLpI/kCE4kcuhePY0b20oWrpDL++wDQ=="
          }
        JSON
      end

      before do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: json_response, headers: {})
      end

      it 'returns decrypted parsed JSON from the response encryptedFeatures' do
        expect(fetch_response['greeting']['rules'][0]).to eq(
          {
            'condition' => { 'country' => 'france' },
            'force'     => 'bonjour'
          }
        )
      end

      context 'when the network request fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 500, body: '💥 Boom!', headers: {})
        end

        it 'raises a FeatureFetchError' do
          expect { fetch_response }.to raise_error Growthbook::FeatureRepository::FeatureFetchError
        end
      end

      context 'when the parsing fails' do
        before do
          stub_request(:get, endpoint)
            .to_return(status: 200, body: '🤨 some unparsable response', headers: {})
        end

        it 'raises a FeatureParseError' do
          expect { fetch_response }.to raise_error Growthbook::FeatureRepository::FeatureParseError
        end
      end

      context 'when the decryption fails' do
        let(:json_response) do
          <<~JSON
            {
              "status": 200,
              "features": {},
              "dateUpdated": "2023-04-03T16:09:00.800Z",
              "encryptedFeatures": "Utj/Xwn7YaTXX8vHosRFQg==.yYuNdFoTv1aebOyh_NOPE_NOPE_NOPE_4nSTMATKaT3mGwrzUUMrGg/3uJ0edpxRdoZcAD778+eDBlT9+i/wc+eMzBTK9KkEWSZG/hljlZjRP8zVbfggm/yy1E87xsGl1JnSkQ+iRyMTsrdEvvo2AkoQqFbmEOvOklcYAIZTMaYsgCOi+9BRbI1s6HLpI/kCE4kcuhePY0b20oWrpDL++wDQ=="
            }
          JSON
        end

        it 'raises a FeatureParseError' do
          expect { fetch_response }.to raise_error Growthbook::FeatureRepository::FeatureParseError
        end
      end
    end
  end

  describe '#fetch! success detection' do
    subject(:repository) do
      described_class.new(endpoint: endpoint, decryption_key: decryption_key)
    end

    let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-repeat' }
    let(:decryption_key) { nil }

    it 'uses its own response when another fetch starts before it returns' do
      features = { 'flag' => { 'defaultValue' => true } }
      stub_request(:get, endpoint)
        .to_return(status: 200, body: JSON.generate('features' => features))
        .then.to_return do
          Fiber.yield
          { status: 500 }
        end
      parses = 0
      allow(JSON).to receive(:parse).and_wrap_original do |parse, *args|
        result = parse.call(*args)
        parses += 1
        Fiber.yield if parses == 1
        result
      end

      first = Fiber.new { repository.fetch! }
      second = Fiber.new { repository.fetch }
      first.resume
      second.resume

      expect(first.resume).to eq(features)
      expect(second.resume).to be_nil
      expect(repository.features_json).to eq(features)
    end

    it 'raises a FeatureParseError when features is an array and keeps the last hash' do
      stub_request(:get, endpoint)
        .to_return(
          status: 200,
          body: '{"features": {"flag": {"defaultValue": true}}, "savedGroups": {"admins": ["a"]}}'
        )
        .then
        .to_return(status: 200, body: '{"features": [], "savedGroups": {"other": ["b"]}}')

      expect(repository.fetch!).to eq('flag' => { 'defaultValue' => true })
      expect { repository.fetch! }.to raise_error Growthbook::FeatureRepository::FeatureParseError
      expect(repository.fetch).to be_nil
      expect(repository.features_json).to eq('flag' => { 'defaultValue' => true })
      expect(repository.saved_groups_json).to eq('admins' => ['a'])
    end

    context 'when the payload has no features defined yet' do
      before do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: '{"status": 200, "features": {}}', headers: {})
      end

      it 'returns an empty hash' do
        expect(repository.fetch!).to eq({})
      end
    end

    context 'when the decrypted features are an array' do
      let(:decryption_key) { 'BhB1wORFmZLTDjbvstvS8w==' }

      it 'raises a FeatureParseError and keeps the last hash' do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: '{"encryptedFeatures": "good"}')
          .then
          .to_return(status: 200, body: '{"encryptedFeatures": "bad", "savedGroups": {"other": ["b"]}}')
        allow(Growthbook::DecryptionUtil).to receive(:decrypt)
                                               .and_return('{"flag":{"defaultValue":true}}', '[]')

        expect(repository.fetch!).to eq('flag' => { 'defaultValue' => true })
        expect { repository.fetch! }.to raise_error Growthbook::FeatureRepository::FeatureParseError
        expect(repository.fetch).to be_nil
        expect(repository.features_json).to eq('flag' => { 'defaultValue' => true })
        expect(repository.saved_groups_json).to eq({})
      end
    end

    context 'when a later encrypted payload cannot be parsed' do
      let(:decryption_key) { 'BhB1wORFmZLTDjbvstvS8w==' }
      let(:good_body) do
        iv = 'a' * 16
        cipher = OpenSSL::Cipher.new('aes-128-cbc').encrypt
        cipher.key = Base64.decode64(decryption_key)
        cipher.iv = iv
        data = cipher.update('{"flag": {"defaultValue": true}}') + cipher.final
        JSON.generate('encryptedFeatures' => "#{Base64.strict_encode64(iv)}.#{Base64.strict_encode64(data)}")
      end

      before do
        stub_request(:get, endpoint)
          .to_return({ status: 200, body: good_body }, { status: 200, body: 'not json' })
        repository.fetch!
      end

      it 'raises a FeatureParseError instead of returning the previous features' do
        expect { repository.fetch! }.to raise_error Growthbook::FeatureRepository::FeatureParseError
      end
    end

    context 'when a later request fails at the network level' do
      before do
        stub_request(:get, endpoint)
          .to_return(status: 200, body: '{"features": {"flag": {"defaultValue": true}}}')
          .then.to_raise(SocketError)
        repository.fetch!
      end

      it 'raises a FeatureFetchError' do
        expect { repository.fetch! }.to raise_error Growthbook::FeatureRepository::FeatureFetchError
      end
    end
  end

  describe '#saved_groups_json' do
    subject(:repository) do
      described_class.new(endpoint: endpoint, decryption_key: decryption_key)
    end

    before do
      stub_request(:get, endpoint)
        .to_return(status: 200, body: json_response, headers: {})
    end

    context 'when the payload includes savedGroups' do
      let(:decryption_key) { nil }
      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-with-groups' }
      let(:json_response) do
        <<~JSON
          {
            "status": 200,
            "features": {},
            "savedGroups": { "admins": ["user-1", "user-2"], "beta": [123, 456] }
          }
        JSON
      end

      it 'exposes the parsed saved groups' do
        repository.fetch
        expect(repository.saved_groups_json).to eq(
          'admins' => %w[user-1 user-2],
          'beta'   => [123, 456]
        )
      end
    end

    context 'when the payload has no savedGroups' do
      let(:decryption_key) { nil }
      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-no-groups' }
      let(:json_response) { '{ "status": 200, "features": {} }' }

      it 'defaults to an empty hash' do
        repository.fetch
        expect(repository.saved_groups_json).to eq({})
      end
    end

    context 'when the payload includes encryptedSavedGroups' do
      let(:decryption_key) { 'BhB1wORFmZLTDjbvstvS8w==' }
      let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-encrypted-groups' }
      let(:json_response) do
        <<~JSON
          {
            "status": 200,
            "features": {},
            "encryptedFeatures": "Utj/Xwn7YaTXX8vHosRFQg==.yYuNdFoTv1aebOyhC7lTUpNSUW9toE4nSTMATKaT3mGwrzUUMrGg/3uJ0edpxRdoZcAD778+eDBlT9+i/wc+eMzBTK9KkEWSZG/hljlZjRP8zVbfggm/yy1E87xsGl1JnSkQ+iRyMTsrdEvvo2AkoQqFbmEOvOklcYAIZTMaYsgCOi+9BRbI1s6HLpI/kCE4kcuhePY0b20oWrpDL++wDQ==",
            "encryptedSavedGroups": "jUmZ+agHSAI5JKtNty1zqQ==.rkUx/e1//+46KeWjlZQGb4rtj/1t6FUVpkrCQJiyEJ/+qmsrAEsVh7tLRZA+eskF"
          }
        JSON
      end

      it 'exposes the decrypted saved groups' do
        repository.fetch
        expect(repository.saved_groups_json).to eq(
          'admins' => %w[user-1 user-2],
          'beta'   => [123, 456]
        )
      end
    end
  end

  describe 'timeouts' do
    let(:endpoint) { 'https://cdn.growthbook.io/api/features/sdk-timeout' }

    it 'defaults to 2 seconds for open and read' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil)
      expect(repo.open_timeout).to eq(2)
      expect(repo.read_timeout).to eq(2)
    end

    it 'accepts custom timeouts' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil, open_timeout: 5, read_timeout: 10)
      expect(repo.open_timeout).to eq(5)
      expect(repo.read_timeout).to eq(10)
    end

    it 'defaults the write timeout to 2 seconds' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil)

      expect(repo.write_timeout).to eq(2)
    end

    it 'accepts a custom write timeout' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil, write_timeout: 5)

      expect(repo.write_timeout).to eq(5)
    end

    it 'validates the write timeout like the others' do
      expect { described_class.new(endpoint: endpoint, decryption_key: nil, write_timeout: 0) }
        .to raise_error(ArgumentError, /positive number of seconds/)
    end

    it 'accepts a sub-second timeout' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil, open_timeout: 0.5, read_timeout: 0.25)
      expect(repo.open_timeout).to eq(0.5)
      expect(repo.read_timeout).to eq(0.25)
    end

    it 'refuses zero rather than clamping it' do
      expect { described_class.new(endpoint: endpoint, decryption_key: nil, open_timeout: 0) }
        .to raise_error(ArgumentError, /positive number of seconds/)
    end

    it 'refuses a negative timeout' do
      expect { described_class.new(endpoint: endpoint, decryption_key: nil, read_timeout: -3) }
        .to raise_error(ArgumentError, /positive number of seconds/)
    end

    it 'refuses a non-numeric timeout' do
      expect { described_class.new(endpoint: endpoint, decryption_key: nil, read_timeout: '2') }
        .to raise_error(ArgumentError, /positive number of seconds/)
    end

    it 'falls back to the default when a timeout is nil' do
      repo = described_class.new(endpoint: endpoint, decryption_key: nil, open_timeout: nil, read_timeout: nil)
      expect(repo.open_timeout).to eq(2)
      expect(repo.read_timeout).to eq(2)
    end

    it 'returns nil when the request times out' do
      stub_request(:get, endpoint).to_timeout
      repo = described_class.new(endpoint: endpoint, decryption_key: nil)
      expect(repo.fetch).to be_nil
    end

    context 'when fetching' do
      let(:clients) { [] }

      before do
        stub_request(:get, endpoint).to_return(status: 200, body: '{"features": {"flag": {"defaultValue": true}}}')
        allow(Net::HTTP).to receive(:new).and_wrap_original do |new, *args|
          new.call(*args).tap { |http| clients << http }
        end
      end

      it 'applies the configured open and read timeouts to the HTTP client' do
        repo = described_class.new(endpoint: endpoint, decryption_key: nil, open_timeout: 3, read_timeout: 4)

        expect(repo.fetch).to eq('flag' => { 'defaultValue' => true })
        expect(clients.size).to eq(1)
        expect(clients.first.open_timeout).to eq(3)
        expect(clients.first.read_timeout).to eq(4)
      end

      it 'applies the configured write timeout to the HTTP client' do
        skip 'Net::HTTP has no write timeout before Ruby 2.6' unless Net::HTTP.method_defined?(:write_timeout)

        repo = described_class.new(endpoint: endpoint, decryption_key: nil, write_timeout: 5)

        expect(repo.fetch).to eq('flag' => { 'defaultValue' => true })
        expect(clients.first.write_timeout).to eq(5)
      end

      it 'still fetches when Net::HTTP has no write timeout (Ruby 2.5)' do
        allow(Net::HTTP).to receive(:new).and_wrap_original do |new, *args|
          new.call(*args).tap do |http|
            allow(http).to receive(:respond_to?).and_call_original
            allow(http).to receive(:respond_to?).with(:write_timeout=).and_return(false)
            allow(http).to receive(:write_timeout=)
            clients << http
          end
        end

        expect(described_class.new(endpoint: endpoint, decryption_key: nil).fetch)
          .to eq('flag' => { 'defaultValue' => true })
        expect(clients.first).not_to have_received(:write_timeout=)
      end

      it 'raises a FeatureFetchError from fetch! when the request times out' do
        stub_request(:get, endpoint).to_timeout

        expect { described_class.new(endpoint: endpoint, decryption_key: nil).fetch! }
          .to raise_error(Growthbook::FeatureRepository::FeatureFetchError)
      end
    end
  end
end
