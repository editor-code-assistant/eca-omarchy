# bin/

Runtime binaries live in `~/.local/bin` (installed by `eca_setup.sh`), not here,
and are never stored in git. A `bin/bb` or `bin/eca` placed here by hand (e.g.
by `install.sh --copy` from a dev checkout) is preferred when present.

Which versions get installed is decided solely by `../pinned-versions.txt`: exact
versions with SHA-256 digests, verified before anything is extracted or run.
