# Security

## Reporting a vulnerability

Please report security problems privately, through GitHub's [private vulnerability reporting](https://github.com/heavycircle/dionysus/security/advisories/new) (Security > Report a vulnerability), not in a public issue or pull request.

Say what is affected (the SDK, the `dino` CLI, the Docker image or the release pipeline), the version (`dino version`, or the image tag), and how to reproduce it. A fix is released as a patch release of every supported line, with an advisory crediting you unless you'd rather not be named.

## Supported versions

Security fixes go to the newest minor release line, as a patch release from its `release-X.Y` branch: after 1.1.0 is out, 1.0.x gets no more fixes. Releases before 1.0 aren't supported; upgrade to the newest release.

## Verifying a download

Release archives and images are built by GitHub Actions from the tagged commit, with a provenance attestation for each (releases from 1.0 on). Check one with the [GitHub CLI](https://cli.github.com/), naming the version you downloaded:

```sh
gh attestation verify dino-<version>-x86_64-linux.tar.xz -R heavycircle/dionysus
gh attestation verify oci://ghcr.io/heavycircle/dionysus:<version> -R heavycircle/dionysus
```

`SHA256SUMS` next to the archives checks that a download is complete (see [Install](docs/guide/install.md)).
