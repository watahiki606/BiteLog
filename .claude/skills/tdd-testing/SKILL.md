---
name: tdd-testing
description: Test writing guidelines for BiteLog, and t-wada's TDD steps for when TDD applies. Use when writing or changing tests. Apply the TDD steps only when the user asks for TDD or a failing test, or when a bug has an obvious, cheap local test target.
---

# Testing strategy

## When to use TDD

Use TDD only when the user asks for TDD or a failing test, or when a bug has an obvious, cheap local test target. In those cases, write the failing test before the fix, as the pstack `tdd` skill describes. Skip TDD when the test path is unclear, expensive, or integration-heavy. Verify the change on the real app instead.

## TDD steps

These steps follow Takuto Wada (t-wada).

1. **Red-Green-Refactor.** Write a failing test. Write the minimal code that makes it pass. Then refactor.
2. **TODO list.** List the test cases before implementation, and start with the simplest one.
3. **Triangulation.** Derive the general rule from several specific examples.
4. **Obvious implementation.** Start with a simple, obvious implementation.
5. **Fake it.** Pass the test with a constant first, then generalize step by step.

Keep each step in a committable state, and keep the tests passing during refactoring.

## Test writing guidelines

- Write tests as readable specifications.
- Give each test a name that says what it checks.
- Use the Arrange-Act-Assert pattern.
- Test one thing per test method.
