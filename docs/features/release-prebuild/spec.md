# Background release builds

After completing a feature, run `./script/build release --background`. The command detaches from the terminal and builds the normal, signed `.build/app/release/Edit.app` using the checkout's default SDK cache. It leaves the installed application and launcher in place. The log is available in `.local/release-jobs/background.log`.

Release jobs in the same checkout share admission across build directories. A new revision retires earlier release builds and their compiler processes before proceeding. Repeated background requests for the same inputs and destination share the running build. Debug builds run independently.

`./script/install [directory]` waits for a matching foreground or background release in this checkout, even if it uses a different output directory. Match the regular Edit app's full build fingerprint, including revision, source inputs, toolchain and SDK. Prefer the running compiler over queued duplicates. Replay that job's compiler output in the terminal and stream new output until the job finishes. Keep the original caller's output available.

Installation retires other release jobs and holds priority through publication of the app and launcher. Requests arriving during installation can resume afterward. After waiting, check the current fingerprint and verify the staged app's signature. If the build fails to produce a valid matching release, fail the installation without retrying or replacing the installed app. With no matching job, reuse a valid signed cache entry or build the release as usual.

## Verification

- Queue two different revisions with the first compiler held pending. Check that the first compiler and its children exit and only the current revision completes.
- Run `./script/check-release-jobs`. Hold a matching background compiler and then a foreground compiler in another output directory. Start installation and check both earlier and new log lines before releasing the compiler. Only the original compiler should publish. Stop a shared compiler early and check that installation fails with the previous app intact.
- Start an install with incompatible running and queued release work, including different inputs at the same revision. Check that incompatible jobs retire and a later background request cannot interrupt installation.
- Finish a background release, then install to a temporary application and launcher directory. Verify that installation reuses the signed bundle for that revision.
