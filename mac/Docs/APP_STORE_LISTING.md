# App Store listing and search (ASO) — 4 November 2026

## 1.16.0: text ready, not submitted (27 December 2026)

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
  17,000 photos, M2 Pro: 27 ms) and no multiple, because the comparison build was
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

Current Store state: **1.15.0 (20) is live**, released automatically on 8 December after review; its What's New covers all 11 locales, and the metadata and screenshots are inherited. See the [1.15.0 release record](Archive/2026-12-08/RELEASE_1.15.0_PREPARATION_2026-12-08.md).

Earlier (18 November): 1.14.1 (19) was released automatically on 18 November after review (submitted 17 November); its What's New covers 1.14.0 and 1.14.1 in all 11 locales, other metadata and screenshots are inherited, and export compliance is unchanged (`usesNonExemptEncryption=false`). See [1.14.1 release record](Archive/2026-11-17/RELEASE_1.14.1_PREPARATION_2026-11-17.md).

Previous state (8 November): 1.13.1 (16) was Ready for Distribution and security update 1.13.2 (17) was Waiting for Review. Apple accepted the delivered build as VALID / VALID_BINARY; export compliance is confirmed as Apple-system cryptography only (`usesNonExemptEncryption=false`).

All 11 localized security notes and exact existing promotional text are saved; descriptions, keywords, 88 screenshots and existing ratings are preserved. Review notes identify the parser maintenance update. The attached `sample-media.zip` is a 33,273,155-byte subset of the unchanged existing review files, below the browser transfer limit. Alex completed the Transporter Deliver click; build selection, compliance and final submission were then completed and verified in App Store Connect. See [1.13.2 release record](Archive/2026-11-08/RELEASE_1.13.2_PREPARATION_2026-11-08.md).

Previous submission state (5 November): live version was 1.12.0 (Ready for Sale). macOS **1.13.1 (16)** was submitted on 5 November 2026 and was **Waiting for Review**, releasing automatically after approval. Later on 5 November it was removed from review once more to replace
all 88 screenshots with active-window recaptures from 1.13.1 (the first set
showed Louppe as an inactive window), then resubmitted at 02:55 UTC with the
same build and export compliance. It replaced the 1.13.0 (15) submission of 4 November, which was removed
from review before Apple reviewed it; the same draft was renamed 1.13.1, so it
keeps all final metadata below for 11 localizations, the 88 new screenshots, no
preview videos (the 1.10-era previews were removed), the 1.12 review notes with
`sample-media.zip`, and export compliance answered as Apple-system cryptography
only. What's New keeps the 1.13 text and adds one line in es-ES, es-MX, pt-BR,
zh-Hans, hi, and ar-SA: the Photos access prompt now appears in that language
(the app has no German, French, or Japanese UI). Build 16 came from
`dist/release-preparation/1.13.1-16-2026-11-04/store/Louppe.pkg` (SHA-256
`0488c0e6…6245`, tag `v1.13.1`, `db6e707`) through one Transporter delivery.

## Baseline (13 Oct – 2 Nov 2026)

45 downloads, 181 impressions, 96 page views, 40.5% conversion. Search: 14
impressions, 3 page views, 7 downloads. Browse: 21 / 6 / 2. Zero ratings.

Mac App Store web search (US, 4 Nov, top 12 results): Louppe is absent for every
generic term tried, including `photo culling`, `culling`, `raw viewer`,
`photo viewer`, `image viewer`, `photo rating`, `cull raw`, `video culling`,
`photo browser`, and `exif viewer`. It ranks #1 for `louppe culling`. A search
for `louppe` is corrected to `loupe`, and Louppe does not appear. About 15 Mac
culling apps put `Cull`, `Culling`, or `RAW` in their name (OptiCull, Cull,
Shuttery, CullKit, Palomino, BridgeLite, ApolloOne, Speed Contact Sheet). The
name "Louppe" alone carries no search terms.

## Apple rules used (checked 4 Nov 2026)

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

## Applied live (4 Nov 2026, version 1.12.0, all 6 locales)

The promotional text was empty everywhere. It now reads:

| Locale | Promotional text |
| --- | --- |
| en-US | Free and open source. Open a folder or memory card, mark keepers with one key, and copy them out. RAW+JPEG pairs, video and audio. No account, import, or upload. |
| es-ES | Gratis y de código abierto. Abre una carpeta o tarjeta, marca las mejores fotos con una tecla y cópialas. RAW+JPEG, vídeo y audio. Sin cuenta, importación ni subidas. |
| pt-BR | Grátis e de código aberto. Abra uma pasta ou cartão, marque as melhores fotos com uma tecla e copie-as. RAW+JPEG, vídeo e áudio. Sem conta, importação ou upload. |
| zh-Hans | 免费开源。打开文件夹或存储卡，一键标记要保留的照片，再复制出来。支持 RAW+JPEG 配对、视频和音频。无需账户、导入或上传。 |
| hi | मुफ़्त और ओपन सोर्स। फ़ोल्डर या मेमोरी कार्ड खोलें, एक कुंजी से अच्छी फ़ोटो चुनें और कॉपी करें। RAW+JPEG, वीडियो और ऑडियो। कोई खाता, इम्पोर्ट या अपलोड नहीं। |
| ar-SA | مجاني ومفتوح المصدر. افتح مجلدًا أو بطاقة ذاكرة، وحدد الصور التي تريد الاحتفاظ بها بمفتاح واحد، ثم انسخها. أزواج RAW+JPEG والفيديو والصوت. بلا حساب أو استيراد أو رفع. |

Why: it is the first text on the product page. It now states what sets Louppe
apart from paid and AI culling apps. It affects conversion, not search.

## Staged for the next Store version

Entered in the 1.13.0 draft on 4 November (name and subtitle on App
Information; keywords, description, promotional text, What's New and
screenshots on the version). Source of truth: `app-store-1.13/metadata.json`.

### Final metadata for 1.13

[metadata.json](app-store-1.13/metadata.json) contains the final six fields for
all 11 locales: name, subtitle, keywords, promotional text, full description,
and What’s New. Names/subtitles below are final; keyword counts are UTF-8 bytes.
The five new locales are en-GB, de-DE, fr-FR, ja, and es-MX.

| Locale | Name | Subtitle | Keywords (bytes) |
| --- | --- | --- | --- |
| en-US | Louppe: Photo Culling & Viewer | Rate & sort RAW, JPEG, video | `loupe,image,browser,exif,metadata,xmp,star,rating,duplicate,burst,picker,selector,sidecar` (89) |
| en-GB | Louppe: Photo Culling & Viewer | Rate & sort RAW, JPEG, video | `loupe,image,browser,exif,metadata,xmp,star,rating,duplicate,burst,picker,organiser,shortlist,cull` (97) |
| de-DE | Louppe: Fotos aussortieren | RAW, JPEG & Video bewerten | `bilder,bildbetrachter,sortieren,auswahl,sterne,metadaten,duplikat,serienaufnahme,lupe` (85) |
| fr-FR | Louppe : tri photo et RAW | Visionneuse JPEG et vidéo | `trier,sélection,image,étoile,métadonnées,doublon,rafale,shortlist,archive,album` (83) |
| ja | Louppe: 写真選別・画像ビューア | RAW+JPEGペア・動画再生・星評価 | `メタデータ,連写,重複,整理,セレクト,ヒストグラム,フォルダ` (81) |
| es-MX | Louppe: Selección de fotos | Visor RAW, JPEG y video | `cull,imágenes,clasificar,ordenar,estrella,metadatos,duplicado,ráfaga,organizer` (80) |
| es-ES | Louppe: Selección de fotos | Visor RAW, JPEG y vídeo | `imágenes,clasificar,ordenar,estrella,metadatos,duplicado,ráfaga,lupa,carpeta,etiqueta` (87) |
| pt-BR | Louppe: Seleção de fotos | Avalie RAW, JPEG e vídeo | `visualizador,imagens,classificar,organizar,estrela,metadados,duplicata,sorter,lupa` (82) |
| zh-Hans | Louppe：照片筛选与 RAW 看图 | JPEG 配对、视频选片与星级评分 | `图片浏览器,元数据,连拍,重复,查看器,culler,heic,tiff,png` (70) |
| hi | Louppe: फ़ोटो चयन | RAW, JPEG और वीडियो देखें | `रेटिंग,मेटाडेटा,छँटाई,गैलरी,culling,viewer` (90) |
| ar-SA | Louppe: فرز الصور | عرض RAW وJPEG وتقييم بالنجوم | `اختيار,بيانات,تكرار,عارض,select,jxl,avif,webp,audio` (72) |

Keep core English terms in en-US/en-GB because they serve different storefront
sets. Spread extra US-indexed English terms: `shortlist` in fr-FR,
`cull,organizer` in es-MX, `sorter` in pt-BR, `culler,heic,tiff,png` in zh-Hans,
and `select,jxl,avif,webp,audio` in ar-SA. Local-language phrases remain the
priority. `loupe` is the generic spelling/brand-search variant seen in Apple’s
correction. No camera brands or competitor names are keywords. Apple’s language
table supports this coverage plan; it does not guarantee that words from
separate localizations combine into every possible search phrase.

Descriptions follow the existing listing’s action → review → media → privacy
→ file safety → requirements structure, adding 1.13 folder navigation, pins,
and Apple Photos. The opening uses “choose the photos to keep” instead of
assuming readers know culling. Photos review is limited to the System Photo
Library; previews exclude Photos edits, iCloud access needs permission, and
folder file actions are unavailable there. The en-GB, de-DE, fr-FR, and ja
descriptions end with the six supported interface languages.

Keep **Photo & Video**; leave the secondary category **empty** (`null` in JSON).
It describes the app accurately; no evidence justifies broadening into
Productivity or Graphics & Design. Release notes describe Store features and
fixes only, without payment or distribution-channel references.

Validated by script: 11 locales, all six required fields; name/subtitle ≤30
characters, promotional text ≤170, description/What’s New ≤4000, keywords ≤100
UTF-8 bytes. Keyword lists have no spaces, empty entries, repeated tokens,
plural duplicates, or repeated name/subtitle/category words.

### Screenshots (order and captions)

Produced 4 November 2026 from authentic captures and Alex's own photographs
(no people); recaptured 5 November from 1.13.1 (`db6e707`) with Louppe as the
active window, same scenes and captions: `media-library/2026-11-04-store/` (README, sources
with hashes, captions for all 11 locales, validation). Eight 2880×1800 images
per locale:

1. **Mark keepers with one key** / Yes/No, stars, and color labels
2. **See the whole shoot** / Open a folder or card. No import.
3. **Review your RAW files** / Work directly with camera originals
4. **Check focus at 100%** / Inspect fine detail
5. **Read camera settings** / Exposure, lens, histogram, film simulation
6. **Copy keepers out** / Originals stay in place
7. **Review video and audio too**
8. **Browse a whole archive** / Every folder, one window

The planned RAW+JPEG pair shot needs a real camera RAW+JPEG pair; the archive
has none (Louppe doesn't pair RAW+JXL), so scene 3 shows RAW review. Known
native-UI issues in captures: Spanish Info truncates "Balance de blancos";
Arabic Copy sheet keeps some LTR control order.

## Other next-version items (not done here)

- **Ratings:** done in 1.13. The Store build asks at most once per version
  through Apple's standard prompt after three clean finished jobs on two
  different days, at least 14 days after any earlier request
  ([APP_STORE.md](APP_STORE.md#rating-requests)); there were 0 ratings before it.
- Keep the website's App Store links tagged (`ct=`). Web Referrer is already the
  second-largest source.

## Measuring

In App Store Connect, open Analytics → Acquisition → Sources. Filter **App Store
Search** (impressions, product page views, downloads, conversion) and **App
Store Browse**. Compare the 14 and 28 days after each change with the 14 and 28
days before it. Note the change date here:

| Date | Change | Expected effect |
| --- | --- | --- |
| 2026-11-04 | Promotional text, 6 locales | Page view → download conversion; no search effect |
| (1.13.1 release; submitted 2026-11-05) | Name, subtitle, keywords, new locales, screenshots, previews removed | Search impressions and downloads; per-storefront impressions in DE, JP, FR, CN |

Also rerun the search checks for the terms above in the US, DE, JP, FR, and CN
storefronts via `apps.apple.com/<cc>/mac/search?term=…`, and record Louppe's
position. Volumes are low (14 search impressions in 3 weeks), so don't judge a
change before 28 days. Change one thing at a time where possible.
