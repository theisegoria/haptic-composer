# Haptic Composer architecture and roadmap

See the [0.2 plan](Version-0.2.md) for proposed features, migration and acceptance tests.

The document window and `haptic-composer` share StudioKit. The front end owns selection, camera and playback. The kit owns project decoding, the processing pipeline, preview geometry and export. The game-facing reader lives in `Runtime`. The app does not need a game checkout.

A `.hapticrules` project is a versioned JSON document with the tool identifier, a name, numerical controls and optional embedded input. Imports may contain private data. Inspect a project before sharing it. `.tactilepattern` is the runtime export. The [engine guide](Engine.md) covers the format and supported inputs.

## Validation and development priorities

These are targets for continued development. A passing demo covers only the included fixture.

1. Verify transport and timing on a physical controller.
2. Calibrate response curves against measured events.
3. Test transport stalls and recovery on hardware. The [offline timing review](Engine.md#review-event-timing) covers 60-second mixed sequences and recovery from bursts that exceed the event queue.
