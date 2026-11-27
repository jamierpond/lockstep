## lockstep: pins a CMake project's dependencies to exact commits

lockstep fetches a CMake project's dependencies and pins each one in
`lockstep.lock` to a commit and a hash of its files, so a configure on any
machine gets the same sources or stops with an error. Reach for it when you
add a dependency to a project that has `lockstep.lock`, move one forward, or
read a configure error that starts with `lockstep:`.

### How a dependency is pinned

The project's `CMakeLists.txt` sets
`CMAKE_PROJECT_TOP_LEVEL_INCLUDES` to `cmake/lockstep.cmake` before `project()`,
then asks for each package:

```cmake
lockstep_add_package(
        NAME eacp
        GITHUB_REPOSITORY eyalamirmusic/eacp
        GIT_TAG develop
        SYSTEM YES
        OPTIONS "EACP_ENABLE_TESTS OFF")
```

`GIT_TAG` is the ref asked for: a tag, a branch or a commit. `lockstep.lock`
records, for each package, that ref, the commit it resolved to and a hash of
the files. Commit `lockstep.lock` with the change that needs it; never edit it
by hand. A branch-pinned package stays at its locked commit until the lock is
updated, whatever the branch does meanwhile. `cmake/lockstep.cmake` downloads
the lockstep release it pins, so a project builds without lockstep installed.

### Locked and update mode

Every configure is `locked` by default: it fetches exactly the locked commit,
checks the hash, and fails when a package is missing from the lock or asked
for at a different URL or ref. After adding a package or changing its
`GIT_TAG`, write the new pins into the lock, then go back to locked mode:

```sh
cmake -B build -DLOCKSTEP_MODE=update
cmake -B build -DLOCKSTEP_MODE=locked
```

`LOCKSTEP_MODE` is a cache variable: a build folder left in `update` keeps
moving branch-pinned packages forward on every configure, so always run the
second line. Most of Jamie's apps wrap the pair as `just update-deps`, which
moves every branch-pinned package to its branch head.

### lockstep update

```sh
lockstep update eacp
```

run in the project folder, moves one package to where its locked ref points
now and rewrites the lock, leaving the others alone. With no name it updates
every package. The CMake is not read: use it when the ref is unchanged and
the branch or tag has moved. It prints `updated 1 package(s); root <hash>`.

### Other commands

- `lockstep verify` checks that each locked package in the cache still hashes
  to its lock hash, printing `ok` or `FAILED` per package.
- `lockstep root` prints the root hash over every package in the lock.
- `-DLOCKSTEP_<Name>_SOURCE=<dir>` on a configure builds against a local
  checkout instead, with a warning.

An installed `lockstep` run inside a project runs the release that project
pins. `lockstep docs` and `lockstep --version` always run the one you typed.

### Exit codes

0 on success. 1 when a command fails, such as `update` given a package the
lock does not have, or `verify` finding a damaged cache entry. 2 for
arguments that do not parse.
