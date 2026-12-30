# Security policy

This is a personal macOS utility. The current review target is Lykos 1.1 Build 42. Earlier builds have no published support commitment.

## Reporting a vulnerability

Use **Security → Report a vulnerability** on the project's GitHub repository if private reporting is available. If that option is missing, request a private contact channel from the maintainer without disclosing technical details. Do not publish sensitive findings in issues or pull requests.

Include the Lykos build, macOS version, expected behavior and a minimal reproduction using disposable files or mocks. Remove usernames, paths, credentials, device identifiers and network details. Never attach a complete scan report, private conversations or a system diagnostic archive.

## Safe testing

Use Dry-Run for previews. Use isolated fixtures for deletion, update and privileged-service tests. Never test fan overrides on live hardware to reproduce a report. The Personal Edition DMG uses local ad hoc signatures and is not notarized. Build from reviewed source and keep Gatekeeper enabled.
