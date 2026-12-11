<!--
Title: type(script): description, e.g.
fix(crossing-repair): fetch coin when the repairer wants more
If the script has a VERSION constant (trade, workorders, ...), bump it and add it to the end of the title: (v1.11.15).
-->

## Why

<!-- The problem. Paste the game text it fails on if you have it. -->

## What

## Testing

- [ ] `bundle exec rubocop` and `bundle exec rspec` pass locally
- [ ] A bug fix has a regression example in `spec/<script>_spec.rb`; new doubles go in `test/test_harness.rb`, not the spec
- [ ] Changed YAML in `data/` or `profiles/` parses, and every new setting is read by a script
