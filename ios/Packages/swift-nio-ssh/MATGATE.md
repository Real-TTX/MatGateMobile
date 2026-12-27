# SwiftNIO SSH with RSA (MatGate's copy)

A copy of [apple/swift-nio-ssh](https://github.com/apple/swift-nio-ssh) **0.15.4** (Apache License 2.0, `LICENSE.txt`), used by `Packages/MatRemote`
(`MatSSH`). Upstream (0.15.5 and `main`, 27.12.2026) has no RSA and no API for a key or signature of one's own.

**Added**
- `Sources/NIOSSH/RSA/RSAKeys.swift`: RSA keys of 2048 to 8192 bits, signatures `rsa-sha2-512` and `rsa-sha2-256` (RFC 8332) through Security.framework,
  `NIOSSHPrivateKey(rsaKey: SecKey)`, `NIOSSHRSAKeyError`. Never SHA-1 (`ssh-rsa` is the name of the key's blob only).
- `Sources/NIOSSH/RSA/RSANegotiation.swift`: `SSH_MSG_EXT_INFO` (RFC 8308) and which algorithm a user key signs with: the best one in the server's
  `server-sig-algs`; without one of ours in it `rsa-sha2-512`, and `rsa-sha2-256` when that is refused.
- `Tests/NIOSSHTests/RSATests.swift`.

**Changed**: every place in the other files is marked `// MatGate:` (`grep -rn "MatGate:" Sources`): the new cases of the keys and signatures, the host key
algorithms (RSA last; `SSHClientConfiguration.knownHostKeyType` first), `ext-info-c` in a client's first key exchange, the message 7, the name of the algorithm in a request to sign in. `Package.swift` has
the library and the tests above only; upstream's examples, benchmarks and tests are not here. No certificates of RSA keys. As a server (MatGate's tests) it
takes signed requests with an RSA key only, not the question before them.

**Taking a newer version**
1. `git log --reverse -- ios/Packages/swift-nio-ssh`: the first commit is upstream unchanged, `git diff <first> -- ios/Packages/swift-nio-ssh` all of the above.
2. Replace `Sources/NIOSSH` and `LICENSE.txt` by the new tag's, commit it alone, put `RSA/` back and apply the diff.
3. `scripts/mac-package.sh swift-nio-ssh test`; then upstream's own `Tests` against the copy once (put them into its `Tests` on the Mac, do not commit them): only
   `HostKeyTests.testUnrecognisedKey` fails (its unknown key is "ssh-rsa"). Then `scripts/mac-package.sh MatRemote test`.
4. The version in `Resources/ThirdPartyNotices.txt`, here, in `MatRemote/Package.swift`, `CLAUDE.md` and `docs/MATGATE.md` › 16.

When upstream has RSA itself: go back to its package.
