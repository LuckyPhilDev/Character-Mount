## [1.16.2] - 2026-12-27

### Fixed
- Opening the Mount Journal in combat no longer throws a blocked action error. The ticks on the mount list appear once combat ends. (Thanks for the report DragonDai)
- **Blizzard's old functions** No longer relies on game functions Blizzard has retired, so per-specialization mounts work for players who have the old-addon fallbacks switched off, and will keep working when Blizzard removes them.
- **Removed forms** Removing the last entry on your list, such as Travel Form, now stops the macro casting it.
- **Resetting your list** `/cmount reset`, `/cmount reset all` and running setup again now clear holiday limits too, and update the macro straight away.
- **Adding to other characters** A mount added to another character starts with default settings there, without old holiday limits.
- **Druids in combat** Clicking the macro in a form during combat no longer raises a blocked action error.
- **Holiday mounts** Holidays are recognised in every game language, not only English.
- **Vashj'ir** The seahorse is recognised as a water mount there on every game language, not only English.
- **Setup checkboxes** Ticking or unticking a mount or a group in Setup now updates the category and group headers above it, which used to keep showing the old state.

## [1.16.1] - 2026-12-02

### Improved
- **Patch 12.1.7** Updated for the new game patch, so the addon loads without being flagged out of date.

## [1.16.0] - 2026-11-14

### Added
- **Vendor mount key** Hold Ctrl as you press the mount macro to summon a mount with a vendor on board, such as the Traveler's Tundra Mammoth, Grand Expedition Yak or a Brutosaur. Change the key or turn it off in the Macros settings.
- **Profession mount key** Pick a key that summons a profession mount, such as the Sky Golem for herbing or a Tailoring carpet. Off by default, set it in the Macros settings.

## [1.15.3] - 2026-10-26

### Added
- **Wago Addons** Lucky's Character Mount is now published on Wago Addons too, so you can install and update it with the Wago app.

## [1.15.2] - 2026-10-13

### Improved
- **Patch 12.1.5** Updated for the new game patch, so the addon loads without being flagged out of date.

## [1.15.1] - 2026-10-07

### Added
- **More from Lucky Phil** The row at the bottom of the What's New page now includes Lucky's Actionbars and Lucky's Loadouts, with a CurseForge link for each.

## [1.15.0] - 2026-10-05

### Added
- **Ground mount key** Choose whether Alt, Ctrl, Shift or no key forces a ground mount when you press the mount macro, in the Macros settings.
- **Key bindings** Summon mount and Summon ground mount appear under Lucky's Character Mount in the game's Key Bindings, so you can mount from a key without placing a macro.

### Fixed
- A mount restored from the Excluded list keeps its Racial, Class or other source label instead of coming back as Manual.
- Fixed an error with the settings panel.

## [1.14.0] - 2026-09-15

### Added
- **Other Char** A button on the New Mount Unlocked popup that lists your other characters in their class colours. Tick the ones you want and the mount is added to each of their lists.

### Fixed
- Learning several mounts back to back now shows the New Mount Unlocked popup for each one in turn, not only the last. (Thanks for the report Tuulani)

