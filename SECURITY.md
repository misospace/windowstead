# Security Policy

## Reporting a vulnerability

Report suspected security vulnerabilities privately through **GitHub Private
Vulnerability Reporting**, which is enabled for this repository: open the
repository's **Security** tab and choose **Report a vulnerability**.

Do not open a public issue, discussion, or pull request with exploit details,
and do not disclose details publicly until a coordinated disclosure date has
been agreed where practical.

Reports are acknowledged within **3 business days** and receive an initial
triage or status response within **7 business days**. Remediation and
disclosure are coordinated privately with the reporter. Resolution time
depends on severity and complexity, so no fixed patch deadline is promised.

## Supported versions

- The `main` branch is supported.
- The most recent published Windowstead release is supported; older releases
  are not guaranteed security fixes.

## Scope

Windowstead is a Godot 4 desktop companion app: an idle colony simulation
that runs in an always-on-top window. It has no network service, no user
accounts, and no remote endpoints. It reads and writes its own save files
under the user's data directory.

Reports that cross a security boundary are in scope, for example:

- code execution on the user's machine triggered by malformed save files or
  game content;
- writes or deletes outside the game's own save directory.

## Not security vulnerabilities

These belong in normal GitHub issues instead:

- gameplay balance issues;
- save files corrupted by ordinary bugs, with no code execution;
- feature requests;
- ordinary bugs with no security impact.
