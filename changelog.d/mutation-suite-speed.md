### Changed

- **The mutation sweep's test command runs about twice as fast.** `AvatarDrawWeightTests` drew the same 20,000 avatars again for each of about 40 shares; it now draws them once (26 s to 2 s alone). `RunnerProfileDetectorGapTests` ran a full capability detection in each of four tests; one detection now serves all four (16 s to 7 s alone). The assertions are unchanged. The sweep runs this command once per mutant.
