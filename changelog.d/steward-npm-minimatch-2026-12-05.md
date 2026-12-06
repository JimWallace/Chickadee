### Security

- **minimatch 11.0.10 in the frontend lint tooling.** The root lockfile moves minimatch from 11.0.9 to 11.0.10, inside the existing override range, to close a low-severity advisory on the shared matcher cache. It is a dev dependency of ESLint only; nothing that the server serves changes.
