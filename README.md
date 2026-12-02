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

## HTTP timeouts

`FeatureRepository` gives up on a request after **2 seconds** by default, instead of Ruby's own 60s, so a slow or unreachable API can't hold a request thread for minutes.

```ruby
Growthbook::FeatureRepository.new(
  endpoint: 'https://cdn.growthbook.io/api/features/sdk-abc123',
  decryption_key: nil,
  open_timeout: 2,  # connecting, including the TLS handshake
  read_timeout: 2,  # each read of the response
  write_timeout: 2  # each write of the request (Ruby 2.6+)
)
```

> **Upgrading:** if your API regularly takes longer than 2 seconds to respond (for example a self-hosted GrowthBook building a large payload), raise `read_timeout`. A timed-out request is handled like any other network failure: `fetch` returns `nil` and `fetch!` raises `FeatureFetchError`.

Timeouts must be positive numbers of seconds (fractions are fine); `nil` uses the default.

