# Contributing to Avatcado for Ruby

Use Ruby 3.3 or newer. The client itself uses only the standard library. Run the tests without an Avatcado account, network service or credentials.

```sh
gem install --no-document minitest:5.27.0 rbs:4.3.0
ruby -Ilib scripts/test.rb
rbs -I sig validate
ruby scripts/test_gates.rb
ruby scripts/verify_package.rb --out .build/candidate
```

Write a failing test before implementing a change. Include rejection paths and malformed responses. Update RBS signatures, executable examples and the changelog when public behavior changes. Review the [compatibility policy](README.md#compatibility).

Use `Avatcado::Testing.mock` or a dedicated transport. Never call live services in public tests. The [contract fixture](tests/fixtures/contract-v1.json) contains 53 synthetic requests for 14 operations and five signed callbacks. Update the reviewed contract at its source before synchronizing this file.

## Packaging and framework checks

Choose a fresh output directory for each run. The verifier checks the complete suite and RBS, builds a deterministic gem, verifies its files and installs it into an empty gem directory outside the checkout. It runs the examples independently of Rails and repeats the tests against the installed package.

```sh
gem install --no-document --local .build/candidate/avatcado-0.1.0.gem
gem install --no-document railties:8.1.4.1 activemodel:8.1.4.1
RAILS_VERSION=8.1.4.1 ruby scripts/verify_package.rb
```

The optional Rails check loads the plain gem in an Active Model consumer. The separate Rails integration tests framework configuration and validations. Public CI covers Ruby 3.3, 3.4 and 4.0, with Rails 8.0, Rails 8.1 and plain Ruby.

The installed-package gateway reads only a local `contract.json` and `AVATCADO_BASE_URL` pointing to HTTP at `127.0.0.1` with an explicit port. It has no production fallback and uses only a synthetic credential. A protected verifier supplies the restricted loopback server and binds integration results to the tested revision and digest.

## Pull requests and releases

Describe the user impact, tests and compatibility implications. Use synthetic examples only. Keep keys, customer data and delivery evidence out of reports and attachments. Use the [security policy](SECURITY.md) for private vulnerability reports.

Public CI verifies artifacts without release credentials. Release maintainers must verify the exact package digest, source revision, protected integration results and compatibility against the previous public release. Never overwrite an existing version. Install the released gem from RubyGems independently and stop promotion if verification fails.
