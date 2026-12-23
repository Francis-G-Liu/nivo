# Nivo brand and design assets

Nivo's source code is open source under the [AGPL-3.0-only license](LICENSE). That includes the code that draws the app's screens.

Nivo's character and artwork are not covered by the AGPL. The only permissions for them are the ones in this file. This file explains what they are, what you can do with them without asking, and what a fork has to change.

Copyright (c) 2026 Joseph Zhou (周瑟夫). All rights reserved, to the extent the law protects these works.

## The Nivo bear

The Nivo bear is the character at the center of Nivo, and the main thing this file protects. It covers the bear as a character, not only the files below: its design, its face and expressions, its poses, its 3D model, its renders and animations, and any other image of the bear, including new versions made from it.

| What | Where |
| --- | --- |
| Illustrations, poses and expressions | The `.png` files in [`native/ios-app/Nivo/Bear/`](native/ios-app/Nivo/Bear) and its `Model/` folder, the `.png` files in [`native/ios-app/Nivo/ActivityBears/`](native/ios-app/Nivo/ActivityBears), [`native/ios-app/Nivo/LaunchArt/LaunchBear.png`](native/ios-app/Nivo/LaunchArt/LaunchBear.png), and [`native/ios-app/Nivo/Chat/NivoFace.png`](native/ios-app/Nivo/Chat/NivoFace.png) |
| 3D model | [`native/ios-app/Nivo/Bear/Model/NivoBear.usdz`](native/ios-app/Nivo/Bear/Model/NivoBear.usdz) |
| Artwork, animations and videos of the bear on the Nivo website and in Nivo's release posts | Outside this repository |

## Other brand assets

| What | Where |
| --- | --- |
| The Nivo app icon, light and dark | [`docs/images/nivo-app-icon.png`](docs/images/nivo-app-icon.png) |
| The earlier Nivo icon | [`docs/images/nivo-icon.png`](docs/images/nivo-icon.png) |
| Promotional images and animations | [`docs/images/nivo-home.gif`](docs/images/nivo-home.gif), [`docs/images/nivo-order-demo.gif`](docs/images/nivo-order-demo.gif), [`docs/images/nivo-hero.gif`](docs/images/nivo-hero.gif), [`docs/images/nivo-hero.zh-CN.gif`](docs/images/nivo-hero.zh-CN.gif), [`docs/images/why-1-errands.png`](docs/images/why-1-errands.png), [`docs/images/why-2-routines.png`](docs/images/why-2-routines.png), [`docs/images/why-3-standalone.png`](docs/images/why-3-standalone.png), [`docs/images/roadmap.png`](docs/images/roadmap.png), [`docs/images/roadmap.zh-CN.png`](docs/images/roadmap.zh-CN.png) |

The 0.5.3 app icon is drawn by [`native/ios-runner/branding/render-app-icon.swift`](native/ios-runner/branding/render-app-icon.swift); `native/ios-app/scripts/make-assets.sh` derives the Home Screen icon and the in-app mark from that one image at build time. The same 256-point companion geometry is drawn inside the app by `native/ios-app/Nivo/Brand/NivoCompanion.swift`.

In this file, "brand assets" means the Nivo bear and everything in the two tables above.

## Not brand assets

This file does not claim anything that belongs to someone else, and it does not restrict the code.

- **Source code.** All code in this repository, including the user interface code and the code and animation data next to the bear's pictures (`.swift`, `.json`), stays under the AGPL-3.0-only license, or under the license of the project it came from.
- **Third-party material.** Other apps' icons (`native/ios-app/Nivo/AppIcons/`, `native/ios-app/Nivo/ProxyIcons/`), AI provider logos (`native/ios-app/Nivo/ProviderIcons/`), the Geist and Allo fonts, contributors' profile pictures in `docs/images/acknowledgments.png`, and the code and designs listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) belong to their owners and keep their own terms.
- **Earlier copies.** This notice applies from the commit that adds it. It does not change the terms of copies published before that commit.

## What you can do without asking

- Build and run Nivo from this repository, with the brand assets unchanged, for yourself or for your team.
- Fork this repository to work on it and send pull requests back.
- Share unchanged copies of this repository or of official Nivo releases.
- Use screenshots, screen recordings and the app icon, unchanged, to write about, review, teach or link to Nivo: articles, videos, tutorials, talks and social posts.
- Say truthfully that your project is "based on Nivo" or "a fork of Nivo".

## What needs written permission

- Using the Nivo bear, the app icon or other brand assets in your own app, website, product, marketing or merchandise.
- Making or publishing new versions of the Nivo bear: redrawings, traced or edited images, new poses or expressions, other 3D models, animations, stickers, or a character that copies the bear's look closely enough to be taken for it.
- Using the name Nivo, the bear or the icon in a way that suggests your product is Nivo, or is made or endorsed by the Nivo project.

## If you publish a fork

The AGPL lets you copy, change and share Nivo's code. It does not give you the brand assets, and it does not let you present your version as Nivo. Before you publish a changed version, or a build of one:

1. Replace the Nivo bear, the app icon and the other brand assets with your own artwork.
2. Give it a name other than Nivo, and app and bundle identifiers of your own.
3. Keep the copyright and license notices that the AGPL requires.

## Asking for permission

Open an issue titled "Brand asset request" and say what you want to use and where. A permission is valid only if it is given in writing.
