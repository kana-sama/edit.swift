# Background release builds

After completing a feature, run `./script/build release --background`. The command detaches from the terminal and builds the normal, signed `.build/app/release/Edit.app` using the checkout's default SDK cache. It leaves the installed application and launcher in place. The log is available in `.local/release-jobs/background.log`.

Release jobs in the same checkout share admission across build directories. A new revision retires earlier release builds and their compiler processes before proceeding. Repeated background requests for the same inputs and destination share the running build. Debug builds run independently.

`./script/install [directory]` takes priority over every active release build in the checkout, including foreground builds and builds waiting for the compiler. It holds priority until it has installed the application and launcher. Requests arriving during the installation can resume afterward. The installer verifies the cached release's fingerprint and signature. Matching inputs skip compilation; missing, stale or invalid output triggers the usual release build.

## Verification

- Queue two different revisions with the first compiler held pending. Check that the first compiler and its children exit and only the current revision completes.
- Start an install with running and queued release work. Check that both release jobs retire before the installer starts its own build and a later background request cannot interrupt installation.
- Finish a background release, then install to a temporary application and launcher directory. Verify that installation reuses the signed bundle for that revision.
