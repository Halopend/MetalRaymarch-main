# Finder action for bundled examples

Run `python3 Scripts/finder/install-quick-action.py` to install **Add to Threshold Examples** for the current macOS user. In Finder, select one or more `.thresh` or `.threshx` scene files (legacy `.threshscene` and `.threshmp` also work), then choose **Quick Actions → Add to Threshold Examples** (or find it under Services). The action copies them into this checkout's `Threshold/Examples/Scenes` folder without replacing existing ones (a `.threshx` keeps its extension, anything else becomes `.thresh`). Rebuild and distribute the app to include the new examples.

The action points to this checkout; rerun the installer if the checkout moves. Scene files should be valid Threshold exports and carry any custom formula they need: an export is a `.threshx`. To ship one as a small `.thresh` that references a formula file instead, run `bash Scripts/manage_bundled_scenes.sh` afterwards. The app deduplicates examples by scene ID, so a scene with an existing ID may not appear as a separate example. To remove the action, delete `~/Library/Services/Add to Threshold Examples.workflow`.

If macOS blocks direct access to a scene inside Threshold's app container (`Operation not permitted`), the action opens a native file picker at that scene's folder. Select the named scene and click **Allow and Add**. The helper reads the file using that explicit access grant and stages a temporary copy for the script; the original remains untouched. Cancelling leaves that scene unimported. Multiple protected scenes each require a selection. This uses Apple's `NSOpenPanel` permission flow, not Full Disk Access or Finder automation.

The access helper uses `/usr/bin/swift` from the Xcode/Command Line Tools installation used to build Threshold. Existing installed actions use the updated script immediately; reinstalling is not necessary unless the checkout moved.

Run regression checks with `python3 -B -m unittest discover -s Scripts/finder -p 'test_*.py'`.
