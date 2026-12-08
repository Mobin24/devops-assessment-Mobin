# Security policy

## Reporting a vulnerability

Please do not open a public issue. Use **Security → Report a vulnerability** on this
repository (GitHub private vulnerability reporting). You should get an answer within a few
days.

Useful details: what is affected (file, endpoint or workflow), how to reproduce it, and what
an attacker could do with it.

## Supported versions

Only the latest commit on `main` and the image built from it are maintained. Older image
tags stay in the registry for rollback, but fixes are not backported.

## How this repository is protected

- No long-lived credentials: GitHub Actions reaches AWS through OIDC with three narrow
  roles, and no AWS keys exist in GitHub or on servers.
- Every pull request is linted, tested and scanned with Trivy before it can be merged;
  `main` is protected, also for admins.
- Actions, base images and dependencies are pinned and kept current by Dependabot.
- The repository history has been scanned for secrets with gitleaks.

Details and the known, accepted risks are in [README section 12](README.md#12-security-considerations).
