# AGENTS.md

See `CLAUDE.md` for project overview, architecture, build instructions, and design decisions.

## Testing

- **Only run integration tests when explicitly asked.**
- `Tests/SpeakCleanTests/TextCleanerIntegrationTests.swift` calls the live DeepSeek API when `DEEPSEEK_API_KEY` is configured.
- Run unit tests only by default:
  ```bash
  swift test --skip TextCleanerIntegrationTests
  ```
- Only run the integration suite when the user explicitly requests it:
  ```bash
  swift test --filter TextCleanerIntegrationTests
  ```
