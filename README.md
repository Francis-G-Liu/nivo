# Nivo Zeus / AltStore Source

Add either URL below in **Zeus**, **AltStore**, **SideStore**, **Feather**, or **ESign** to pull and update unsigned Nivo builds directly from GitHub Releases:

- **Local edition (includes `NivoTunnel.appex`)**:
  `https://raw.githubusercontent.com/Francis-G-Liu/nivo/zeus-source/source.json`
- **External edition (no packet-tunnel extension, suited for free Apple ID / sideloading)**:
  `https://raw.githubusercontent.com/Francis-G-Liu/nivo/zeus-source/source-external.json`

## Refresh after publishing a new `local-vX.Y.Z-BUILD` release

```sh
python3 scripts/release/update-zeus-source.py --out-dir /path/to/zeus-source-checkout
```

Commit and push the updated `source.json` and `source-external.json` to the `zeus-source` branch.
