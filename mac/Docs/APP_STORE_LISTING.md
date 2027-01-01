# App Store listing and search

## Text for 1.16.0

[metadata.json](app-store-1.16/metadata.json) holds the name, subtitle, keywords,
promotional text, description and What’s New for 15 locales: the 11 live ones and
Polish, Korean, Italian and Dutch, which go out with 1.16. It replaces the text of
24 December. Names, subtitles and keywords of the 11 live locales are unchanged.
Since 31 December the promotional text, the description and What’s New open with
the task, choosing the good photos quickly, in Alex’s own voice.

- What’s New leads with getting to the best photos faster, then cameras on a cable, speed and the map. The description
  names cameras and the map, and says that six anonymous counts are sent only
  after Share. The old “no app analytics” sentence is gone, because it would be false.
- The speed line gives one absolute figure from the changelog (Yes or No in Gallery,
  17,000 photos, M2 Pro: 15 ms) and no multiple, because the comparison build was
  1.16 before the speed work and not 1.15.
- Paste it only with a build that has the six counts, and check it against the
  final changelog first. If Share fails in the signed Store build, remove its What’s
  New line and the last part of the description’s third paragraph.
- A second agent checked every language on 27 December against the app’s own names.
  No native speaker has. Hindi, Arabic and Korean need one most.

Add this to the review notes, after the usage-counts paragraph of
[APP_STORE.md](APP_STORE.md#usage-counts), and attach sample photos with GPS data:

> New in 1.16: cameras on a USB cable. Connect a camera that offers its photos over
> USB (PTP or MTP) and choose it on the start screen. Louppe uses ImageCaptureCore
> and the com.apple.security.device.usb entitlement. It shows the photos without
> copying them. Export copies the chosen ones to a folder. If the camera
> lets a computer delete photos, Clean Up deletes them only after the person confirms, and first puts a copy in the Mac’s
> Trash. No camera is needed to review the rest of the app.
>
> New in 1.16: the map. Open a folder of photos that contain GPS data and choose
> Map in the toolbar, or press M. Nothing loads until the person chooses Show Map.
> Louppe does not use Location Services and never asks for the Mac’s location.

## Apple rules (checked 4 November 2026)

- Indexed: name, subtitle, keywords, and categories, plus downloads and ratings.
  The description and promotional text are not indexed. ([Apple: search](https://developer.apple.com/app-store/search/))
- Name and subtitle: 30 characters each. Keywords: 100 **bytes** (CJK characters
  take 3 bytes each). Use commas with no spaces, and don't repeat words already
  in the name, subtitle, or category ("photo" and "video" come from Photo &
  Video). Treat plurals as repeats. No competitor or trademark names.
  ([field reference](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information))
- Promotional text: 170 characters, editable without review.
- Storefront languages ([table](https://developer.apple.com/help/app-store-connect/reference/app-store-localizations/)):
  US indexes en-US + Arabic, Simplified/Traditional Chinese, French, Korean,
  pt-BR, Russian, es-MX, and Vietnamese. Germany indexes German + **en-GB**,
  Japan Japanese + en-US, China zh-Hans + en-GB, France French + en-GB. Germany
  and France therefore don't index en-US keywords, so an en-GB localization is
  needed.

## Search terms: evidence

**Choose “Louppe: Photo Culling & Viewer” (30 characters).** Ranked priorities
for useful discovery: **1. photo culling / cull photos; 2. photo viewer / image
viewer; 3. RAW viewer; 4. sort photos / photo sorter / organizer; 5. photo picker /
selector; 6. video culling.** Viewer probably has broader reach; culling has
stronger keeper-selection intent. This is a qualitative judgement, not a volume
ranking. Keep video in the subtitle. Checked **4 November 2026**:

- [Apple hints for `photo cull`](https://search.itunes.apple.com/WebObjects/MZSearchHints.woa/wa/hints?clientApplication=Software&cc=us&term=photo%20cull)
  start with `photo culling`; [`photo view`](https://search.itunes.apple.com/WebObjects/MZSearchHints.woa/wa/hints?clientApplication=Software&cc=us&term=photo%20view)
  starts with `photo viewer`. `image viewer` and `photo sorter` also appear;
  `raw view` and `video cull` returned none. These are general software hints,
  including iOS, not Mac-only popularity scores.
- [Google autocomplete](https://suggestqueries.google.com/complete/search?client=firefox&hl=en&gl=US&q=photo%20culling%20app)
  returns `photo culling app mac`; other probes return `cull photos on mac`,
  `photo viewer mac`, `image viewer mac`, and `raw viewer mac`. Sorter/sorting
  leans toward library cleanup; selector/picker toward dating, AI, and web tools;
  video culling also toward games. Suggestions establish wording, not volumes.
- Mac result pages checked: [US](https://apps.apple.com/us/mac/search?term=photo%20culling),
  [GB](https://apps.apple.com/gb/mac/search?term=photo%20viewer),
  [DE](https://apps.apple.com/de/mac/search?term=fotos%20aussortieren),
  [FR](https://apps.apple.com/fr/mac/search?term=tri%20photo),
  [JP](https://apps.apple.com/jp/mac/search?term=写真選別),
  [CN](https://apps.apple.com/cn/mac/search?term=选片),
  [ES](https://apps.apple.com/es/mac/search?term=selección%20de%20fotos),
  [MX](https://apps.apple.com/mx/mac/search?term=selección%20de%20fotos),
  [BR](https://apps.apple.com/br/mac/search?term=seleção%20de%20fotos),
  [IN](https://apps.apple.com/in/mac/search?term=photo%20culling).
  Local listings support *Fotos aussortieren / Bildbetrachter*, *tri photo /
  visionneuse*, *写真選別 / 画像ビューア*, *选片 / 看图*, *selección / visor*,
  *seleção / visualizador*. Local Apple hints also returned the DE/FR/JP/CN
  selection terms; tested ES/MX prefixes returned none. Mac pages include
  compatible iOS apps, so result counts are not native-Mac demand estimates.
- Native competitors use both intents: [OptiCull – Fast Photo Culling](https://apps.apple.com/us/app/opticull-fast-photo-culling/id6448657895?mt=12)
  / “Cull your photoshoots 10x fast”; [ApolloOne – Photo Video Viewer](https://apps.apple.com/us/app/apolloone-photo-video-viewer/id1044484672?mt=12)
  / “RAW culling & EXIF editor”; [Pixea](https://apps.apple.com/us/app/pixea/id1507782672?mt=12)
  / “Modern Image Viewer & Editor”. These show market vocabulary, not demand.
- Mac users ask [“How are you all culling your photos on Mac?”](https://www.reddit.com/r/fujifilm/comments/1qwvwny/photo_culling/)
  and request a [photo viewer with favoriting and copying](https://www.reddit.com/r/MacOS/comments/1d77vej/photo_viewer_w_favoriting_copying_functionality/).
  Both describe Louppe’s task.
- **Trends blocked:** US, GB, and worldwide comparisons (4 Nov 2025–4 Nov 2026)
  returned HTTP 429. No values or volume ratios are claimed. [Google’s guidance](https://newsinitiative.withgoogle.com/resources/trainings/google-trends/basics-of-google-trends/)
  also cautions that sampled, normalized interest can show zero for low-volume
  terms. Apple hints and result rankings cannot substitute for measured volumes.

## Keywords, category and release notes

Each list stays within 100 bytes, without spaces or repeated words. Keep core English
terms in en-US/en-GB because they serve different storefront sets. Spread extra
US-indexed English terms: `shortlist` in fr-FR, `cull,organizer` in es-MX, `sorter`
in pt-BR, `culler,heic,tiff,png` in zh-Hans, and `select,jxl,avif,webp,audio` in
ar-SA. Local-language phrases remain the priority. `loupe` is the generic
spelling/brand-search variant seen in Apple’s correction. No camera brands or competitor
names are keywords. Apple’s language table supports this coverage plan; it does not
guarantee that words from separate localizations combine into every possible search
phrase.

Keep **Photo & Video**; leave the secondary category **empty** (`null` in JSON).
It describes the app accurately; no evidence justifies broadening into
Productivity or Graphics & Design. Release notes describe Store features and
fixes only, without payment or distribution-channel references.

## Screenshots (order and captions)

Eight 2880×1800 images per locale, without people:

1. **Mark keepers with one key** / Yes/No, stars, and color labels
2. **See the whole shoot** / Open a folder or card. No import.
3. **Review your RAW files** / Work directly with camera originals
4. **Check focus at 100%** / Inspect fine detail
5. **Read camera settings** / Exposure, lens, histogram, film simulation
6. **Copy keepers out** / Originals stay in place
7. **Review video and audio too**
8. **Browse a whole archive** / Every folder, one window

## Measuring

In App Store Connect, open Analytics → Acquisition → Sources. Filter **App Store
Search** (impressions, product page views, downloads, conversion) and **App
Store Browse**. Compare the 14 and 28 days after each change with the 14 and 28
days before it. Note the change date here:

| Date | Change | Expected effect |
| --- | --- | --- |
| 2026-11-04 | Promotional text, 6 locales | Page view → download conversion; no search effect |
| 2026-11-05 (sent with 1.13.1) | Name, subtitle, keywords, new locales, screenshots, previews removed | Search impressions and downloads; per-storefront impressions in DE, JP, FR, CN |

Also rerun the search checks for the terms above in the US, DE, JP, FR, and CN
storefronts via `apps.apple.com/<cc>/mac/search?term=…`, and record Louppe's position.
Before these changes there were 14 search impressions, 181 impressions in all and 45
downloads in three weeks (13 October to 2 November 2026). Volumes are low, so don't
judge a change before 28 days. Change one thing at a time where possible.
