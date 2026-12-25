# Claude Code CLI usage examples

Check the installed CLI and loaded configuration before using these examples.

## Read-only review

```bash
claude --print --permission-mode plan --tools "Read,Glob,Grep" \
  --disallowedTools "mcp__*" --output-format json -- \
  "Read the parser and its tests. List untested edge cases by file and line."
```

## Scoped edit

Use when the user has authorized workspace edits. Run any required shell validation in the calling environment.

```bash
claude --print --permission-mode acceptEdits --tools "Read,Glob,Grep,Edit,Write" \
  --disallowedTools "mcp__*" -- \
  "Update the parser usage examples in README.md only."
```

Verify the diff independently and report any tool denial or incomplete work. Also treat an exit status of 1 with `is_error: true` (auto mode could not check an action, Claude Code 2.1.337+) as incomplete work, and do not opt out of that error with the environment variable unless the user explicitly asks.
