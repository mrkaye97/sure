# Testing

Use Rails Minitest and fixtures for behavioral tests; do not introduce RSpec
tests or factories.

- Mirror `app/` under `test/` and name files `*_test.rb`.
- Keep fixtures small: normally two or three per model representing base cases.
  Create edge cases within the test that needs them. Use Rails helpers for large
  data sets, such as [`EntriesTestHelper`](../../test/support/entries_test_helper.rb).
- Tests cover the financial calculations, transaction matching and the Plaid
  adapter. [`pages_render_test.rb`](../../test/integration/pages_render_test.rb)
  loads each main page; add new pages to it instead of writing controller tests.
- Test code paths that significantly increase confidence. Do not add tests merely
  to verify ActiveRecord's built-in persistence or duplicate another class's tests.
- Respect class boundaries: verify query outputs and that commands receive the
  correct arguments. Do not inspect another class's internal implementation.
- Use Mocha for stubs/mocks. Prefer `OpenStruct` for mock instances, or a small mock
  class for complex cases. Only mock what the test needs; do not stub return values
  that are irrelevant to the behavior under test.
- Stub external API calls; VCR and WebMock refuse any request that is not stubbed.

For example, when testing an orchestrator, set the command expectation before
calling the subject, then check the subject's returned result:

```ruby
test "passes the result to the processor" do
  CustomEventProcessor.expects(:process_result).with(4).once

  assert_equal 4, ExampleClass.new.do_something
end
```

This illustrates a test boundary; it does not prescribe new classes. Follow existing
model tests for real fixtures.

Run the [checks](development.md#checks-before-pushing) before pushing.
