# Changelog

## Unreleased

- `FeatureRepository#fetch!` now returns an empty hash for a valid empty features object. Applications that rescued `FeatureParseError` to load bundled defaults for empty features should check for an empty hash instead. Payloads whose features value is missing or is a non-object still raise `FeatureParseError`.
