# Frame times over time

One place for frame times, so a scene can be compared with itself across builds under the same settings.

```
settings/<settings>.json                          what was switched on, size, view, how to run it
results/<device>/<scene>/<settings>.csv           one line for each version measured, oldest first
```

`python3 Benchmarks/History/history.py show polychora` prints the lines with the change from one to the next. `add` writes a line, `check` looks for mistakes.

## Rules

1. A settings file never changes once it has results. Another size, view or switch is a new file with a new name.
2. Measure the version before and the version after in one sitting, and give both the same `session`. The Mac's speed drifts with heat, battery and other apps, so lines from different sessions are only a rough guide.
3. Add lines, never edit or remove old ones. A bad measurement gets a new line and a `note`.
4. `commit` is the app's commit. Use one that is pushed or will be.
5. `scene_file` is the fingerprint of the scene's file. `show` says so when the scene itself changed, since times before and after that do not compare.
6. Keep raw logs and pictures out of the repository.

`Baselines/` stays what it was: the fixed reference for `Scripts/perf-gate.sh`.
