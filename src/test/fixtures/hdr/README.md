These tiny synthetic HEIC files contain a constant gray SDR base and an Apple auxiliary gain map: black on the left, white on the right, with MakerApple tags 33=1 and 48=0 (8× headroom). They contain no camera imagery.

`apple-gain-1.heic` is landscape. `apple-gain-6.heic` carries orientation 6, testing inherited primary-image rotation when the auxiliary has no transform of its own. ImageIO on macOS generated them using `swift generate.swift <output-directory>`. Keep the files small; the current pair is under 3 KiB total.
