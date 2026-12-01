# Changelog

## Unreleased

- `FeatureRepository#fetch!` now returns an empty hash for a valid empty features object. Applications that rescued `FeatureParseError` to load bundled defaults for empty features should check for an empty hash instead. Payloads whose features value is missing or is a non-object still raise `FeatureParseError`.

## [2.1.0](https://github.com/growthbook/growthbook-ruby/compare/v2.0.0...v2.1.0) (2026-11-30)


### Features

* add remote saved groups (savedGroupReferencesRemote) ([#49](https://github.com/growthbook/growthbook-ruby/issues/49)) ([6ca8004](https://github.com/growthbook/growthbook-ruby/commit/6ca8004a5ccb5fcbf0083864a7f32901a709b7ab))
