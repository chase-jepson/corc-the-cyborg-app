# Corc runtime (vendored)

The Corc avatar: art and code from the Corc avatar project, a separate repository. The artwork is not under the MIT
License (see `NOTICE`). Nothing here is edited by hand.

## Files

Five files, about 1.3 MB, no dependencies and no build step. Load order matters.

| File | Role |
| --- | --- |
| `corc-vector.svg` | The avatar. Insert it inline, once. |
| `corc-arm-3d.js` | Arm kinematics (`window.CorcArm3D`) |
| `corc-renderer.js` | Applies a pose to the SVG (`window.CorcRenderer`) |
| `corc-animations.js` | The 18 animations (`window.CorcAnimationDefinitions`) |
| `corc-controller.js` | Playback clock (`window.CorcAnimationController`) |

`corc-capture.js` (SVG to PNG export) is not shipped.

`MANIFEST.json` records each file's source hash, vendored hash and size, the 18 animation names with their kind and
`enabled` flag, the source commit, and whether the source files differed from that commit.

## Update

```sh
Scripts/vendor-corc.sh import <design folder>
Scripts/vendor-corc.sh verify <design folder>
```

Import only reads the design folder. It removes trailing blanks and refuses an absolute home-folder path or a
source-map comment. `Scripts/check-corc-pin.sh` (in the gate) fails when a file here stops matching the manifest.

`check-corc-pin.sh` proves only that the files agree with the manifest. Only `vendor-corc.sh verify <design folder>`,
run by hand, proves they came from the recorded commit.
