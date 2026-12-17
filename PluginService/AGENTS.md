# Plugin runtime

This sandboxed XPC service executes JavaScriptCore. Exchange serialized events and pages through PluginRuntimeProtocol. Keep permissions and host actions in Asky.

After building the app, run `App/Tests/run-plugin-runtime-regression.sh` from the repository root to check execution, timeout and recovery.
