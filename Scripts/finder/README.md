# Finder action for bundled examples

Run `python3 Scripts/finder/install-quick-action.py` to install **Add to Threshold Examples** for the current macOS user. In Finder, select one or more `.threshscene` or `.thresh` files, then choose **Quick Actions → Add to Threshold Examples** (or find it under Services). The action copies them into this checkout's `Threshold/Examples/Scenes` folder without replacing existing files. Rebuild and distribute the app to include the new examples.

The action points to this checkout; rerun the installer if the checkout moves. Scene files should be valid Threshold exports and carry any custom formula they need. The app deduplicates examples by scene ID, so a scene with an existing ID may not appear as a separate example. To remove the action, delete `~/Library/Services/Add to Threshold Examples.workflow`.
