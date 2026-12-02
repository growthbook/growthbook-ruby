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

`FeatureRepository` had no way to send a header, so a deployment that puts GrowthBook behind an authenticated gateway or proxy could not get past it. Pass `request_headers` to add whatever the gateway expects to every features request:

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

Everything is checked at construction, so a bad header fails where you set it rather than turning into an unexplained `nil` from `fetch` later. Names must be valid HTTP tokens and are stored stripped; values must not contain CR or LF, and `nil` is refused rather than sent as an empty header.

`Accept-Encoding` is the one header you cannot set: `Net::HTTP` requests gzip and decodes the response for us, and overriding it silently turns that decoding off. It raises an `ArgumentError`, case-insensitively, and is listed in `Growthbook::FeatureRepository::RESERVED_HEADERS`. Anything else is yours to send, including `Cache-Control` and `User-Agent`.

Keep secrets out of the source: read them from the environment or your secrets manager, as above. `#inspect` redacts header values, so `p repo`, `pp repo`, a console session or `logger.debug(repo)` don't print the credential. That is all it covers: anything that reads instance variables directly still sees the values, for example Rails' `as_json` / `to_json`, `to_yaml`, `Marshal.dump`, or an error reporter configured to serialise an object's instance variables. Don't hand the repository to those, and treat it like the credential it holds.

