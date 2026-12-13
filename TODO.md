# TODO

## Revisit later (Dec 12, 2026)

- [ ] Node 20 -> 25 for the Tailwind build stage in `Dockerfile` (Dependabot PR #4, held). Node 25 is a major jump and the Docker build with it has not been verified (no Docker daemon on the dev host). Build the image in CI or a lab host, then merge; consider an LTS release instead of 25.
- [ ] Backend modules are many versions behind (`go list -u -m all` in backend/), mostly transitive. govulncheck reports no vulnerabilities as of Dec 12, 2026, so only bump when needed.
