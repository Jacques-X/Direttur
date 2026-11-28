# Vendored copy of XToolsKit

This folder is a copy of the shared XTools package (`XTools/XToolsKit`), so Direttur builds from a
plain `git clone` on any Mac. Only what the build needs is copied: `Package.swift`, `Sources`,
`Tests` and the README. Icons, assets and scripts stay in the original.

Copied from XToolsKit commit `26b17d4`.

To bring in changes made in the original (when `../XToolsKit` sits beside Direttur):

    ./scripts/sync-xtoolskit.sh

Edit the original, not this copy, so Spazju, Folja and Librerija get the change too.
