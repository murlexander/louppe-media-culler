#!/usr/bin/env python3
"""App Store text for Louppe on iPhone and iPad. Checks Apple's limits and writes listing.json. Exit 1 on any failure.
Name, subtitle, category, age rating and privacy page are shared with the Mac app and are not changed here."""
import json, pathlib, re, sys

L = {}
def add(locale, promo, keywords, *paragraphs):
    L[locale] = dict(promotionalText=promo, keywords=keywords, description="\n\n".join(paragraphs))

EN = ("Sort a trip on your iPhone or iPad. Mark photos and videos Yes or No, compare similar shots, and import only your keepers from a camera or card. Free, no account or ads.",
 "Choose which photos and videos to keep on your iPhone or iPad. Open a trip, an album or a few days, mark Yes or No, and put your keepers in an album. Louppe is free and made by a photographer.",
 "Louppe finds your trips from the dates and places of your photos. Look through them in a grid, hold one to see it large, or open it and go through the rest one by one. Zoom in and flick between two similar photos at the same spot to see which one is sharp. Undo takes back a mark.",
 "Connect a camera or card reader and look through the card before you import anything. Mark the photos you want, and Louppe copies only those to Photos. Import RAW and JPEG together, or only one of them. Louppe never changes anything on the card. If the cable comes loose, the next import continues with the rest.",
 "Filter by photos, videos, file type or mark. Group similar shots and bursts into stacks if you like. Screenshots and receipts stay hidden until you want to see them.",
 "When you’re done, put your picks in order and add them to a new or existing album. You can also delete the photos you marked No. iOS asks you first, and they stay in Recently Deleted for 30 days. Share your picks through AirDrop, Messages and other apps.",
 "Your marks stay on your device, and your photos go only where you share them. Louppe has no account, ads or tracking, and never edits a photo. Browsing downloads nothing from iCloud. If you share a photo whose original is only in iCloud, Photos fetches it from your own library first.",
 "Requires iOS 26 or iPadOS 26. Cameras and card readers connect by cable or adapter, and RAW support depends on the camera. Marks don’t sync with Louppe on the Mac.")
add("en-US", EN[0], "cull,select,picker,organizer,album,trip,import,camera,sd,card,reader,similar,burst,cleanup,loupe", *EN[1:])
add("en-GB", EN[0], "cull,select,picker,organiser,album,trip,import,camera,sd,card,reader,similar,burst,tidy,loupe", *EN[1:])

add("de-DE",
 "Sortiere deine Reise auf iPhone oder iPad. Markiere Fotos und Videos mit Ja oder Nein, vergleiche ähnliche Bilder und importiere nur deine Auswahl. Gratis, ohne Konto.",
 "bilder,sortieren,auswahl,album,reise,import,kamera,speicherkarte,kartenleser,serienbild,aufräumen",
 "Wähle auf iPhone oder iPad aus, welche Fotos und Videos du behalten möchtest. Öffne eine Reise, ein Album oder ein paar Tage, markiere mit Ja oder Nein und lege deine Auswahl in ein Album. Louppe ist kostenlos und von einem Fotografen entwickelt.",
 "Louppe findet deine Reisen anhand von Datum und Ort deiner Fotos. Sieh sie im Raster durch, halte ein Foto gedrückt, um es groß zu sehen, oder öffne es und gehe die übrigen einzeln durch. Zoome hinein und wechsle zwischen zwei ähnlichen Fotos an derselben Stelle, um zu sehen, welches scharf ist. Eine Markierung lässt sich zurücknehmen.",
 "Schließe eine Kamera oder einen Kartenleser an und sieh die Karte durch, bevor du etwas importierst. Markiere die gewünschten Fotos, und Louppe kopiert nur diese in die Fotos-App. Importiere RAW und JPEG zusammen oder nur eines davon. Louppe ändert nie etwas auf der Karte. Löst sich das Kabel, macht der nächste Import mit dem Rest weiter.",
 "Filtere nach Fotos, Videos, Dateityp oder Markierung. Auf Wunsch werden ähnliche Bilder und Serien zu Stapeln gruppiert. Screenshots und Belege bleiben ausgeblendet, bis du sie sehen möchtest.",
 "Bringe zum Schluss deine Auswahl in die richtige Reihenfolge und füge sie einem neuen oder vorhandenen Album hinzu. Mit Nein markierte Fotos kannst du auch löschen. iOS fragt vorher nach, und sie bleiben 30 Tage unter „Zuletzt gelöscht“. Teile deine Auswahl über AirDrop, Nachrichten und andere Apps.",
 "Deine Markierungen bleiben auf deinem Gerät, und deine Fotos gehen nur dorthin, wo du sie teilst. Louppe hat kein Konto, keine Werbung und kein Tracking und bearbeitet keine Fotos. Beim Durchsehen wird nichts aus iCloud geladen. Teilst du ein Foto, dessen Original nur in iCloud liegt, holt die Fotos-App es zuerst aus deiner eigenen Mediathek.",
 "Erfordert iOS 26 oder iPadOS 26. Kameras und Kartenleser werden per Kabel oder Adapter verbunden. Welche RAW-Dateien funktionieren, hängt von der Kamera ab. Markierungen werden nicht mit Louppe auf dem Mac synchronisiert. Die App ist auf Englisch.")

add("fr-FR",
 "Triez votre voyage sur iPhone ou iPad. Marquez photos et vidéos Oui ou Non, comparez les vues similaires et n’importez que votre choix. Gratuit, sans compte ni pub.",
 "trier,sélection,album,voyage,importer,appareil,carte,sd,lecteur,rafale,similaire,nettoyer,image",
 "Choisissez les photos et vidéos à garder sur votre iPhone ou iPad. Ouvrez un voyage, un album ou quelques jours, marquez Oui ou Non, puis placez votre sélection dans un album. Louppe est gratuit et créé par un photographe.",
 "Louppe retrouve vos voyages d’après les dates et les lieux de vos photos. Parcourez-les dans une grille, maintenez le doigt sur une photo pour la voir en grand, ou ouvrez-la et passez les autres une à une. Zoomez et passez d’une photo à une autre semblable au même endroit pour voir laquelle est nette. Vous pouvez annuler une marque.",
 "Connectez un appareil photo ou un lecteur de carte et parcourez la carte avant toute importation. Marquez les photos voulues : Louppe ne copie que celles-là dans Photos. Importez le RAW et le JPEG ensemble, ou un seul des deux. Louppe ne modifie jamais rien sur la carte. Si le câble se débranche, l’importation suivante reprend avec le reste.",
 "Filtrez par photos, vidéos, type de fichier ou marque. Regroupez si vous le souhaitez les vues similaires et les rafales. Les captures d’écran et les reçus restent masqués jusqu’à ce que vous vouliez les voir.",
 "À la fin, mettez votre sélection dans l’ordre et ajoutez-la à un album nouveau ou existant. Vous pouvez aussi supprimer les photos marquées Non. iOS vous demande d’abord confirmation, et elles restent 30 jours dans les suppressions récentes. Partagez votre sélection par AirDrop, Messages et d’autres apps.",
 "Vos marques restent sur votre appareil, et vos photos ne vont que là où vous les partagez. Louppe n’a ni compte, ni publicité, ni suivi, et ne retouche aucune photo. Parcourir vos photos ne télécharge rien depuis iCloud. Si vous partagez une photo dont l’original est seulement dans iCloud, Photos la récupère d’abord dans votre propre photothèque.",
 "Nécessite iOS 26 ou iPadOS 26. Les appareils photo et lecteurs de carte se connectent par câble ou adaptateur. La prise en charge du RAW dépend de l’appareil photo. Les marques ne se synchronisent pas avec Louppe sur Mac. L’app est en anglais.")

ES = ("Ordena tu viaje en el iPhone o iPad. Marca fotos y vídeos con Sí o No, compara tomas parecidas e importa solo las que quieras. Gratis, sin cuenta ni anuncios.",
 "Elige qué fotos y vídeos conservar en tu iPhone o iPad. Abre un viaje, un álbum o unos días, marca Sí o No y guarda tu selección en un álbum. Louppe es gratis y está hecho por un fotógrafo.",
 "Louppe encuentra tus viajes por las fechas y los lugares de tus fotos. Míralas en una cuadrícula, mantén pulsada una para verla en grande, o ábrela y pasa las demás una a una. Amplía y alterna entre dos fotos parecidas en el mismo punto para ver cuál está nítida. Puedes deshacer una marca.",
 "Conecta una cámara o un lector de tarjetas y revisa la tarjeta antes de importar nada. Marca las fotos que quieras y Louppe copiará solo esas a Fotos. Importa RAW y JPEG juntos, o solo uno de los dos. Louppe nunca cambia nada en la tarjeta. Si se suelta el cable, la siguiente importación continúa con el resto.",
 "Filtra por fotos, vídeos, tipo de archivo o marca. Si quieres, agrupa las tomas parecidas y las ráfagas. Las capturas de pantalla y los recibos quedan ocultos hasta que quieras verlos.",
 "Al terminar, pon tu selección en orden y añádela a un álbum nuevo o existente. También puedes eliminar las fotos marcadas con No. iOS te pregunta antes, y permanecen 30 días entre las eliminadas recientemente. Comparte tu selección por AirDrop, Mensajes y otras apps.",
 "Tus marcas se quedan en tu dispositivo y tus fotos solo van adonde las compartes. Louppe no tiene cuentas, anuncios ni seguimiento, y no edita ninguna foto. Ver tus fotos no descarga nada de iCloud. Si compartes una foto cuyo original solo está en iCloud, Fotos lo obtiene antes de tu propia fototeca.",
 "Requiere iOS 26 o iPadOS 26. Las cámaras y los lectores de tarjetas se conectan por cable o adaptador. La compatibilidad con RAW depende de la cámara. Las marcas no se sincronizan con Louppe en el Mac. La app está en inglés.")
add("es-ES", ES[0], "imágenes,ordenar,elegir,álbum,viaje,importar,cámara,tarjeta,sd,lector,ráfaga,limpiar,similares", *ES[1:])
MX = [t.replace("vídeo", "video").replace("mantén pulsada", "mantén presionada").replace("añádela", "agrégala").replace("en el Mac", "en la Mac") for t in ES]
add("es-MX", MX[0], "cull,imágenes,ordenar,elegir,álbum,viaje,importar,cámara,tarjeta,sd,lector,ráfaga,limpiar", *MX[1:])

add("pt-BR",
 "Organize sua viagem no iPhone ou iPad. Marque fotos e vídeos com Sim ou Não, compare fotos parecidas e importe só as escolhidas. Grátis, sem conta nem anúncios.",
 "imagens,organizar,escolher,álbum,viagem,importar,câmera,cartão,sd,leitor,sequência,limpar,cull",
 "Escolha quais fotos e vídeos manter no iPhone ou iPad. Abra uma viagem, um álbum ou alguns dias, marque Sim ou Não e coloque as escolhidas em um álbum. O Louppe é grátis e feito por um fotógrafo.",
 "O Louppe encontra suas viagens pelas datas e pelos lugares das fotos. Veja tudo em uma grade, mantenha o dedo em uma foto para vê-la grande, ou abra-a e passe pelas outras uma a uma. Amplie e alterne entre duas fotos parecidas no mesmo ponto para ver qual está nítida. Dá para desfazer uma marcação.",
 "Conecte uma câmera ou um leitor de cartão e veja o cartão antes de importar qualquer coisa. Marque as fotos que você quer, e o Louppe copia só essas para o app Fotos. Importe RAW e JPEG juntos ou só um deles. O Louppe nunca altera nada no cartão. Se o cabo se soltar, a próxima importação continua com o restante.",
 "Filtre por fotos, vídeos, tipo de arquivo ou marcação. Se quiser, agrupe fotos parecidas e sequências. Capturas de tela e recibos ficam ocultos até você querer vê-los.",
 "No fim, coloque as escolhidas em ordem e adicione-as a um álbum novo ou existente. Você também pode apagar as fotos marcadas com Não. O iOS pergunta antes, e elas ficam 30 dias entre os itens apagados recentemente. Compartilhe as escolhidas por AirDrop, Mensagens e outros apps.",
 "Suas marcações ficam no seu aparelho, e suas fotos só vão para onde você as compartilha. O Louppe não tem conta, anúncios nem rastreamento e não edita fotos. Ver suas fotos não baixa nada do iCloud. Se você compartilhar uma foto cujo original está só no iCloud, o app Fotos a busca antes na sua própria fototeca.",
 "Requer iOS 26 ou iPadOS 26. Câmeras e leitores de cartão são conectados por cabo ou adaptador. A compatibilidade com RAW depende da câmera. As marcações não são sincronizadas com o Louppe no Mac. O app está em inglês.")

add("ja",
 "旅行の写真をiPhoneやiPadで選別。写真と動画に「はい」「いいえ」を付け、似た写真を見比べ、カメラやカードから残すものだけを読み込めます。無料、アカウント不要、広告なし。",
 "整理,アルバム,旅行,読み込み,カメラ,SDカード,連写,類似,セレクト",
 "残しておきたい写真と動画を、iPhoneやiPadで選べます。旅行、アルバム、または数日分を開いて「はい」か「いいえ」を付け、選んだものをアルバムに入れます。Louppeは無料で、写真家が作っています。",
 "Louppeは写真の日付と場所から旅行を見つけます。グリッドで一覧し、長押しで大きく表示し、開けば1枚ずつ見ていけます。拡大したまま、似た2枚を同じ位置で切り替えて、どちらにピントが合っているかを確かめられます。付けた印は取り消せます。",
 "カメラやカードリーダーをつなぐと、読み込む前にカードの中身を見られます。欲しい写真に印を付けると、それだけを「写真」にコピーします。RAWとJPEGは両方でも、片方だけでも読み込めます。カードの中身は一切変更しません。ケーブルが抜けても、次の読み込みで残りから続けられます。",
 "写真、動画、ファイル形式、印で絞り込めます。似た写真や連写をまとめて表示することもできます。スクリーンショットやレシートは、見たいときまで隠れています。",
 "最後に、選んだ写真を並べ替えて、新しいアルバムまたは既存のアルバムに追加します。「いいえ」を付けた写真は削除もできます。その前にiOSが確認し、削除した写真は30日間「最近削除した項目」に残ります。選んだ写真は、AirDropやメッセージなどのアプリで共有できます。",
 "印はデバイスから出ません。写真が送られるのは、共有した相手だけです。アカウント、広告、トラッキングはなく、写真を編集することもありません。写真を見るだけなら、iCloudからは何もダウンロードしません。オリジナルがiCloudにしかない写真を共有するときは、「写真」が先にご自身のライブラリから取得します。",
 "iOS 26またはiPadOS 26以降が必要です。カメラやカードリーダーはケーブルまたはアダプタで接続します。RAWの対応はカメラによって異なります。印はMac版Louppeと同期しません。アプリの表示は英語です。")

add("zh-Hans",
 "在 iPhone 或 iPad 上整理旅行照片和视频：标记“是”或“否”，对比相似照片，只从相机或存储卡导入想留下的。免费，无需账号，没有广告。",
 "整理,相册,旅行,导入,相机,存储卡,读卡器,连拍,相似,清理",
 "在 iPhone 或 iPad 上挑选要保留的照片和视频。打开一次旅行、一个相簿或几天的照片，标记“是”或“否”，再把选中的放进相簿。Louppe 免费，由一位摄影师制作。",
 "Louppe 根据照片的日期和地点找出您的旅行。您可以在网格中浏览，长按一张查看大图，也可以打开后逐张查看。放大后，在同一位置来回切换两张相似的照片，看看哪一张更清晰。标记可以撤销。",
 "连接相机或读卡器，在导入之前先浏览卡里的内容。标记想要的照片，Louppe 只把这些复制到“照片”。RAW 和 JPEG 可以一起导入，也可以只导入其中一种。Louppe 从不更改卡上的任何内容。如果数据线松脱，下次导入会继续处理剩下的照片。",
 "按照片、视频、文件类型或标记筛选。需要时，可以把相似照片和连拍归为一组。截屏和收据会先隐藏，想看时再显示。",
 "完成后，排好所选照片的顺序，添加到新相簿或已有相簿。您也可以删除标记为“否”的照片。iOS 会先征求您的同意，照片会在“最近删除”中保留 30 天。您可以通过隔空投送、信息和其他 App 共享所选照片。",
 "您的标记留在设备上，照片只会发送到您共享的地方。Louppe 没有账号、广告或跟踪，也不会编辑照片。浏览照片不会从 iCloud 下载任何内容。如果您共享的照片原件只存放在 iCloud 中，“照片”会先从您自己的图库中取回。",
 "需要 iOS 26 或 iPadOS 26。相机和读卡器通过数据线或转接器连接，RAW 支持取决于相机。标记不会与 Mac 上的 Louppe 同步。App 界面为英文。")

add("hi",
 "iPhone या iPad पर अपनी यात्रा की फ़ोटो और वीडियो छाँटें। हाँ या नहीं चुनें, मिलती-जुलती फ़ोटो की तुलना करें और कैमरे से सिर्फ़ पसंदीदा लाएँ। मुफ़्त, बिना खाते के।",
 "छँटाई,एल्बम,यात्रा,कैमरा,कार्ड,cull,import,album",
 "iPhone या iPad पर चुनें कि कौन-सी फ़ोटो और वीडियो रखनी हैं। कोई यात्रा, एल्बम या कुछ दिन खोलें, हाँ या नहीं चुनें और पसंदीदा फ़ोटो एल्बम में डालें। Louppe मुफ़्त है और इसे एक फ़ोटोग्राफ़र ने बनाया है।",
 "Louppe आपकी फ़ोटो की तारीख़ और जगह से आपकी यात्राएँ ढूँढता है। उन्हें ग्रिड में देखें, बड़ा देखने के लिए किसी फ़ोटो को दबाए रखें, या उसे खोलकर बाकी फ़ोटो एक-एक करके देखें। ज़ूम करें और दो मिलती-जुलती फ़ोटो को एक ही जगह पर बदल-बदलकर देखें कि कौन-सी साफ़ है। चुनाव वापस भी लिया जा सकता है।",
 "कैमरा या कार्ड रीडर जोड़ें और कुछ भी इंपोर्ट करने से पहले कार्ड देखें। जो फ़ोटो चाहिए उन्हें चुनें, Louppe सिर्फ़ उन्हीं को Photos में कॉपी करता है। RAW और JPEG साथ में लाएँ या सिर्फ़ एक। Louppe कार्ड पर कभी कुछ नहीं बदलता। केबल निकल जाए तो अगला इंपोर्ट बाकी फ़ोटो से आगे बढ़ता है।",
 "फ़ोटो, वीडियो, फ़ाइल प्रकार या अपने चुनाव के हिसाब से फ़िल्टर करें। चाहें तो मिलती-जुलती फ़ोटो और बर्स्ट को समूह में रखें। स्क्रीनशॉट और रसीदें तब तक छिपी रहती हैं जब तक आप उन्हें देखना न चाहें।",
 "आख़िर में चुनी हुई फ़ोटो को क्रम में लगाएँ और नए या मौजूदा एल्बम में जोड़ें। जिन फ़ोटो पर आपने नहीं चुना, उन्हें हटा भी सकते हैं। iOS पहले आपसे पूछता है, और वे 30 दिन तक हाल ही में हटाई गई फ़ोटो में रहती हैं। चुनी हुई फ़ोटो AirDrop, Messages और दूसरे ऐप से शेयर करें।",
 "आपके चुनाव आपके डिवाइस पर ही रहते हैं, और आपकी फ़ोटो सिर्फ़ वहीं जाती हैं जहाँ आप उन्हें शेयर करते हैं। Louppe में खाता, विज्ञापन या ट्रैकिंग नहीं है और यह किसी फ़ोटो को संपादित नहीं करता। फ़ोटो देखने से iCloud से कुछ डाउनलोड नहीं होता। अगर आप ऐसी फ़ोटो शेयर करते हैं जिसकी मूल फ़ाइल सिर्फ़ iCloud में है, तो Photos पहले उसे आपकी अपनी लाइब्रेरी से लाता है।",
 "iOS 26 या iPadOS 26 ज़रूरी है। कैमरा और कार्ड रीडर केबल या अडैप्टर से जुड़ते हैं। RAW का समर्थन कैमरे पर निर्भर है। चुनाव Mac वाले Louppe के साथ सिंक नहीं होते। ऐप अंग्रेज़ी में है।")

add("ar-SA",
 "رتّب صور رحلتك ومقاطع الفيديو على iPhone أو iPad. اختر نعم أو لا، وقارن الصور المتشابهة، واستورد ما تريده فقط من الكاميرا أو البطاقة. مجاني وبلا حساب أو إعلانات.",
 "اختيار,ألبوم,رحلة,استيراد,كاميرا,بطاقة,cull,import",
 "اختر الصور ومقاطع الفيديو التي تريد الاحتفاظ بها على iPhone أو iPad. افتح رحلة أو ألبومًا أو بضعة أيام، واختر نعم أو لا، ثم ضع ما اخترته في ألبوم. Louppe مجاني ومن صنع مصوّر.",
 "يجد Louppe رحلاتك من تواريخ صورك وأماكنها. تصفّحها في شبكة، أو اضغط مطوّلًا على صورة لرؤيتها كبيرة، أو افتحها وانتقل بين البقية واحدة تلو الأخرى. كبّر وتنقّل بين صورتين متشابهتين عند الموضع نفسه لترى أيهما أوضح. ويمكنك التراجع عن أي علامة.",
 "وصّل كاميرا أو قارئ بطاقات وتصفّح البطاقة قبل استيراد أي شيء. علّم الصور التي تريدها، وسينسخ Louppe هذه الصور فقط إلى تطبيق الصور. استورد RAW وJPEG معًا أو أحدهما فقط. لا يغيّر Louppe أي شيء على البطاقة. وإذا انفصل الكابل، يتابع الاستيراد التالي ما تبقّى.",
 "رشّح حسب الصور أو الفيديو أو نوع الملف أو العلامة. ويمكنك جمع الصور المتشابهة واللقطات المتتابعة في مجموعات. تبقى لقطات الشاشة والإيصالات مخفية إلى أن تريد رؤيتها.",
 "في النهاية، رتّب ما اخترته وأضفه إلى ألبوم جديد أو موجود. ويمكنك أيضًا حذف الصور التي اخترت لها لا. يسألك iOS أولًا، وتبقى 30 يومًا ضمن المحذوفات مؤخرًا. شارك ما اخترته عبر AirDrop والرسائل وتطبيقات أخرى.",
 "تبقى علاماتك على جهازك، ولا تذهب صورك إلا إلى حيث تشاركها. لا يتضمن Louppe حسابات أو إعلانات أو تتبعًا، ولا يعدّل أي صورة. لا ينزّل تصفّح الصور أي شيء من iCloud. وإذا شاركت صورة نسختها الأصلية في iCloud فقط، يجلبها تطبيق الصور أولًا من مكتبتك الخاصة.",
 "يتطلب iOS 26 أو iPadOS 26. تتصل الكاميرات وقارئات البطاقات بكابل أو محوّل، ويعتمد دعم RAW على الكاميرا. لا تتزامن العلامات مع Louppe على Mac. واجهة التطبيق بالإنجليزية.")

# Shared with the Mac app, as they are in App Store Connect on 26 December 2026. Apple already indexes these words.
SHARED = {"en-US": "Louppe: Photo Culling & Viewer Rate & sort RAW, JPEG, video", "en-GB": "Louppe: Photo Culling & Viewer Rate & sort RAW, JPEG, video",
 "de-DE": "Louppe: Fotos aussortieren RAW, JPEG & Video bewerten", "fr-FR": "Louppe : tri photo et RAW Visionneuse JPEG et vidéo",
 "es-ES": "Louppe: Selección de fotos Visor RAW, JPEG y vídeo", "es-MX": "Louppe: Selección de fotos Visor RAW, JPEG y video",
 "pt-BR": "Louppe: Seleção de fotos Avalie RAW, JPEG e vídeo", "ja": "Louppe: 写真選別・画像ビューア RAW+JPEGペア・動画再生・星評価",
 "zh-Hans": "Louppe：照片筛选与 RAW 看图 JPEG 配对、视频选片与星级评分", "hi": "Louppe: फ़ोटो चयन RAW, JPEG और वीडियो देखें", "ar-SA": "Louppe: فرز الصور عرض RAW وJPEG وتقييم بالنجوم"}
bad = []
for locale, f in L.items():
    n = dict(promotionalText=len(f["promotionalText"]), description=len(f["description"]), keywords=len(f["keywords"].encode()))
    for k, most in dict(promotionalText=170, description=4000, keywords=100).items():
        if not 0 < n[k] <= most: bad.append(f"{locale}: {k} is {n[k]} of {most}")
    words = f["keywords"].lower().split(",")
    if any(w != w.strip() or len(w) < 2 for w in words) or len(set(words)) != len(words): bad.append(f"{locale}: keywords")
    bad += [f"{locale}: {w} is in the name or subtitle" for w in words if w in re.findall(r"\w+", SHARED[locale].lower())]
    everything = " ".join(f.values())
    if re.search("[—–]|github|revolut|pocket|android", everything, re.I): bad.append(f"{locale}: a dash or a name that may not be there")
    if len(f["description"].split("\n\n")) != 7: bad.append(f"{locale}: paragraphs")
    if not locale.startswith("en") and not re.search("Englisch|anglais|inglés|inglês|英語|英文|अंग्रेज़ी|بالإنجليزية", f["description"]): bad.append(f"{locale}: does not say that the app is in English")
    print(locale, n)
if set(L) != set(SHARED): bad.append("locales differ from the Mac app's")
print("\n".join(["FAILED"] + bad) if bad else f"ok: {len(L)} languages within Apple's limits")
if not bad: (pathlib.Path(__file__).parent / "listing.json").write_text(json.dumps(L, ensure_ascii=False, indent=1) + "\n")
sys.exit(bool(bad))
