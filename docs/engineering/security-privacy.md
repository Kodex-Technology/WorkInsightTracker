# Security and privacy

- No typed content, passwords, or clipboard capture
- Explicit disclosure during onboarding
- Screenshots are encrypted at rest; keys use OS secure storage when available, with a stable key file in the per-user app-support directory as a desktop resilience fallback
- No client secrets in the binary
- Sensitive-app exclusions honored
- Local DB file permissions follow OS norms
- Future sync must use authenticated TLS endpoints
