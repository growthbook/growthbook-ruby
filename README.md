![](https://docs.growthbook.io/images/hero-ruby-sdk.png)

# GrowthBook Ruby SDK

[GrowthBook](https://www.growthbook.io) is a modular feature flagging and experimentation platform.

This is the Ruby client library that lets you evaluate feature flags and run experiments (A/B tests) within a Ruby application.

![Build Status](https://github.com/growthbook/growthbook-ruby/workflows/Build/badge.svg) [![Gem Version](https://badge.fury.io/rb/growthbook.svg)](https://badge.fury.io/rb/growthbook) ![Code coverage badge](badge.svg)

## Installation

Install the gem:

    gem install growthbook


## Usage Guide

See the [official documentation](https://docs.growthbook.io/lib/ruby).

## Custom request headers

`FeatureRepository` sends no headers of its own, so a deployment that puts GrowthBook behind an authenticated gateway or proxy had no way to get past it. Pass `request_headers` to add whatever the gateway expects to every features request:

```ruby
repository = Growthbook::FeatureRepository.new(
  endpoint: 'https://gb-proxy.example.com/api/features/sdk-abc123',
  decryption_key: nil,
  request_headers: {
    'Authorization' => "Bearer #{ENV.fetch('GROWTHBOOK_GATEWAY_TOKEN')}",
    'X-Tenant'      => 'acme'
  }
)
```

Header names and values are stringified. `User-Agent`, `If-None-Match` and `Cache-Control` are managed by the SDK and raise an `ArgumentError` at construction if passed — overriding them would change request semantics rather than configure them. The check is case-insensitive, and the list is available as `Growthbook::FeatureRepository::RESERVED_HEADERS`.

Keep secrets out of the source: read them from the environment or your secrets manager, as above. The SDK never logs header values.

