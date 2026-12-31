#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""App Store text for Louppe on iPhone and iPad. Checks Apple's limits and writes listing.json. Exit 1 on any failure.
Name, subtitle, category, age rating and privacy page are shared with the Mac app and are not changed here."""
import json, pathlib, re, sys

L = {}
def add(locale, promo, keywords, *paragraphs):
    L[locale] = dict(promotionalText=promo, keywords=keywords, description="\n\n".join(paragraphs))

EN = ("Sort a trip on your iPhone or iPad. Mark photos and videos Yes or No, compare similar shots, and import only what you want from a camera or card. Free, no account or ads.",
 "Choose which photos and videos to keep on your iPhone or iPad. Open a trip, an album or a few days, mark Yes or No, and put your keepers in an album. Louppe is free and made by a photographer.",
 "Louppe finds your trips from the dates and places of your photos and shows them on a map. Look through a trip in a grid and open a photo to see it large. Slide sideways to go through the photos, then, without lifting your finger, up for Yes or down for No, or press the Yes and No buttons. Zoom in and flick between two similar photos at the same spot to see which one is sharp. Videos play in place. Undo takes back a mark.",
 "Connect a camera or card reader and look through its photos and videos before you import anything. Mark the ones you want, and Louppe copies only those to Photos. Import RAW and JPEG together, or only one of them. Louppe never writes to a card or camera and deletes nothing there. If the cable comes loose, the next import continues with the rest.",
 "Filter by mark, by photos or videos, or by file type. Group similar shots and bursts if you like. Screenshots and receipts stay hidden until you want to see them.",
 "When you’re done, put your picks in order and add them to a new or existing album, or share them through AirDrop, Messages and other apps. The bin deletes the photo in view, and the Delete button under the grid takes the photos you marked No and says how many. Nothing is deleted before iOS has asked you, and deleted photos stay in Recently Deleted for 30 days.",
 "On iPad, you can also use a trackpad, a mouse or a keyboard. Two fingers on the trackpad go through the photos, F marks Yes, D marks No, and the menu bar holds the commands.",
 "Your marks stay on your device, and your photos go only where you share them. Louppe has no account, ads or tracking, and never edits a photo. Browsing downloads nothing from iCloud. If you share a photo or tap Play on a video whose original is only in iCloud, Photos fetches it from your own library first. The map comes from Apple when you open Trips. Louppe asks once whether to share five anonymous counts, and sends none unless you agree.",
 "Requires iOS 26 or iPadOS 26. Cameras and card readers connect by cable or adapter, and RAW support depends on the camera. Marks don’t sync with Louppe on the Mac.")
add("en-US", EN[0], "cull,select,picker,organizer,album,trip,import,camera,map,card,reader,similar,burst,cleanup,loupe", *EN[1:])
add("en-GB", EN[0], "cull,select,picker,organiser,album,trip,import,camera,map,card,reader,similar,burst,tidy,loupe", *EN[1:])

add("de-DE",
 "Sortiere Reisen auf iPhone oder iPad. Markiere Fotos und Videos mit Ja oder Nein und importiere von Kamera oder Karte nur deine Auswahl. Gratis, ohne Konto und Werbung.",
 "bilder,sortieren,auswahl,album,reise,import,kamera,speicherkarte,kartenleser,serienbild,aufräumen",
 "Wähle auf iPhone oder iPad aus, welche Fotos und Videos du behalten möchtest. Öffne eine Reise, ein Album oder ein paar Tage, markiere mit Ja oder Nein und lege deine Auswahl in ein Album. Louppe ist kostenlos und von einem Fotografen entwickelt.",
 "Louppe findet deine Reisen anhand von Datum und Ort deiner Fotos und zeigt sie auf einer Karte. Sieh eine Reise im Raster durch und öffne ein Foto, um es groß zu sehen. Wische zur Seite, um die Fotos durchzugehen, dann, ohne den Finger zu heben, nach oben für Ja oder nach unten für Nein, oder drücke die Tasten für Ja und Nein. Zoome hinein und wechsle zwischen zwei ähnlichen Fotos an derselben Stelle, um zu sehen, welches scharf ist. Videos spielen direkt an ihrem Platz. Eine Markierung lässt sich zurücknehmen.",
 "Schließe eine Kamera oder einen Kartenleser an und sieh die Fotos und Videos darauf durch, bevor du etwas importierst. Markiere, was du möchtest, und Louppe kopiert nur das in die Fotos-App. Importiere RAW und JPEG zusammen oder nur eines davon. Louppe schreibt nie auf eine Karte oder Kamera und löscht dort nichts. Löst sich das Kabel, macht der nächste Import mit dem Rest weiter.",
 "Filtere nach Markierung, nach Fotos oder Videos oder nach Dateityp. Auf Wunsch werden ähnliche Bilder und Serien gruppiert. Screenshots und Belege bleiben ausgeblendet, bis du sie sehen möchtest.",
 "Bringe zum Schluss deine Auswahl in die richtige Reihenfolge und füge sie einem neuen oder vorhandenen Album hinzu, oder teile sie über AirDrop, Nachrichten und andere Apps. Der Papierkorb löscht das Foto, das du gerade siehst. Die Löschen-Taste unter dem Raster nimmt die mit Nein markierten Fotos und nennt ihre Anzahl. Nichts wird gelöscht, bevor iOS dich gefragt hat, und gelöschte Fotos bleiben 30 Tage unter „Zuletzt gelöscht“.",
 "Auf dem iPad kannst du auch Trackpad, Maus oder Tastatur verwenden. Zwei Finger auf dem Trackpad blättern durch die Fotos, F markiert mit Ja, D mit Nein, und die Menüleiste enthält die Befehle.",
 "Deine Markierungen bleiben auf deinem Gerät, und deine Fotos gehen nur dorthin, wo du sie teilst. Louppe hat kein Konto, keine Werbung und kein Tracking und bearbeitet keine Fotos. Beim Durchsehen wird nichts aus iCloud geladen. Teilst du ein Foto oder tippst du bei einem Video auf Wiedergabe und das Original liegt nur in iCloud, holt die Fotos-App es zuerst aus deiner eigenen Mediathek. Die Karte kommt von Apple, wenn du die Reisen öffnest. Louppe fragt einmal, ob du fünf anonyme Zählwerte teilen möchtest, und sendet ohne deine Zustimmung keinen.",
 "Erfordert iOS 26 oder iPadOS 26. Kameras und Kartenleser werden per Kabel oder Adapter verbunden. Welche RAW-Dateien funktionieren, hängt von der Kamera ab. Markierungen werden nicht mit Louppe auf dem Mac synchronisiert. Die App ist auf Englisch.")

add("fr-FR",
 "Triez vos voyages sur iPhone ou iPad. Marquez photos et vidéos Oui ou Non, et n’importez d’un appareil ou d’une carte que votre sélection. Gratuit, sans compte ni pub.",
 "trier,sélection,album,voyage,importer,appareil,carte,lecteur,rafale,similaire,nettoyer,image",
 "Choisissez les photos et les vidéos à garder sur votre iPhone ou iPad. Ouvrez un voyage, un album ou quelques jours, marquez Oui ou Non, puis placez votre sélection dans un album. Louppe est gratuit et créé par un photographe.",
 "Louppe retrouve vos voyages d’après les dates et les lieux de vos photos et les montre sur une carte. Parcourez un voyage dans une grille et ouvrez une photo pour la voir en grand. Glissez sur le côté pour passer d’une photo à l’autre, puis, sans lever le doigt, vers le haut pour Oui ou vers le bas pour Non, ou touchez les boutons Oui et Non. Zoomez et passez d’une photo à une autre semblable au même endroit pour voir laquelle est nette. Les vidéos se lisent sur place. Vous pouvez annuler une marque.",
 "Connectez un appareil photo ou un lecteur de carte et parcourez ses photos et vidéos avant toute importation. Marquez ce que vous voulez garder : Louppe ne copie que cela dans Photos. Importez le RAW et le JPEG ensemble, ou un seul des deux. Louppe n’écrit jamais sur une carte ou un appareil photo et n’y supprime rien. Si le câble se débranche, l’importation suivante reprend avec le reste.",
 "Filtrez par marque, par photos ou vidéos, ou par type de fichier. Regroupez si vous le souhaitez les vues similaires et les rafales. Les captures d’écran et les reçus restent masqués jusqu’à ce que vous vouliez les voir.",
 "À la fin, mettez votre sélection dans l’ordre et ajoutez-la à un album nouveau ou existant, ou partagez-la par AirDrop, Messages et d’autres apps. La corbeille supprime la photo affichée, et le bouton de suppression sous la grille prend les photos marquées Non et indique leur nombre. Rien n’est supprimé avant qu’iOS vous ait demandé confirmation, et les photos supprimées restent 30 jours dans les suppressions récentes.",
 "Sur iPad, vous pouvez aussi utiliser un trackpad, une souris ou un clavier. Deux doigts sur le trackpad font défiler les photos, F marque Oui, D marque Non, et la barre des menus contient les commandes.",
 "Vos marques restent sur votre appareil, et vos photos ne vont que là où vous les partagez. Louppe n’a ni compte, ni publicité, ni suivi, et ne retouche aucune photo. Parcourir vos photos ne télécharge rien depuis iCloud. Si vous partagez une photo ou lancez la lecture d’une vidéo dont l’original est seulement dans iCloud, Photos le récupère d’abord dans votre propre photothèque. La carte vient d’Apple quand vous ouvrez les voyages. Louppe vous demande une seule fois si vous voulez partager cinq compteurs anonymes et n’en envoie aucun sans votre accord.",
 "Nécessite iOS 26 ou iPadOS 26. Les appareils photo et lecteurs de carte se connectent par câble ou adaptateur. La prise en charge du RAW dépend de l’appareil photo. Les marques ne se synchronisent pas avec Louppe sur Mac. L’app est en anglais.")

ES = ("Ordena tu viaje en el iPhone o iPad. Marca fotos y vídeos con Sí o No, compara tomas parecidas e importa de la cámara o tarjeta solo lo que quieras. Gratis, sin cuenta.",
 "Elige qué fotos y vídeos conservar en tu iPhone o iPad. Abre un viaje, un álbum o unos días, marca Sí o No y guarda tu selección en un álbum. Louppe es gratis y está hecho por un fotógrafo.",
 "Louppe encuentra tus viajes por las fechas y los lugares de tus fotos y los muestra en un mapa. Mira un viaje en una cuadrícula y abre una foto para verla en grande. Desliza hacia un lado para pasar las fotos, y luego, sin levantar el dedo, hacia arriba para Sí o hacia abajo para No, o pulsa los botones Sí y No. Amplía y alterna entre dos fotos parecidas en el mismo punto para ver cuál está nítida. Los vídeos se reproducen en su sitio. Puedes deshacer una marca.",
 "Conecta una cámara o un lector de tarjetas y revisa sus fotos y vídeos antes de importar nada. Marca lo que quieras y Louppe copiará solo eso a Fotos. Importa RAW y JPEG juntos, o solo uno de los dos. Louppe nunca escribe en una tarjeta o cámara ni borra nada en ella. Si se suelta el cable, la siguiente importación continúa con el resto.",
 "Filtra por marca, por fotos o vídeos, o por tipo de archivo. Si quieres, agrupa las tomas parecidas y las ráfagas. Las capturas de pantalla y los recibos quedan ocultos hasta que quieras verlos.",
 "Al terminar, pon tu selección en orden y añádela a un álbum nuevo o existente, o compártela por AirDrop, Mensajes y otras apps. La papelera elimina la foto que estás viendo, y el botón de eliminar bajo la cuadrícula toma las fotos marcadas con No e indica cuántas son. No se elimina nada antes de que iOS te pregunte, y las fotos eliminadas permanecen 30 días entre las eliminadas recientemente.",
 "En el iPad también puedes usar un trackpad, un ratón o un teclado. Con dos dedos en el trackpad pasas las fotos, F marca Sí, D marca No y la barra de menús reúne los comandos.",
 "Tus marcas se quedan en tu dispositivo y tus fotos solo van adonde las compartes. Louppe no tiene cuentas, anuncios ni seguimiento, y no edita ninguna foto. Ver tus fotos no descarga nada de iCloud. Si compartes una foto o reproduces un vídeo cuyo original solo está en iCloud, Fotos lo obtiene antes de tu propia fototeca. El mapa viene de Apple cuando abres los viajes. Louppe pregunta una sola vez si quieres compartir cinco recuentos anónimos y no envía ninguno si no aceptas.",
 "Requiere iOS 26 o iPadOS 26. Las cámaras y los lectores de tarjetas se conectan por cable o adaptador. La compatibilidad con RAW depende de la cámara. Las marcas no se sincronizan con Louppe en el Mac. La app está en inglés.")
add("es-ES", ES[0], "imágenes,ordenar,elegir,álbum,viaje,importar,cámara,tarjeta,mapa,lector,ráfaga,limpiar", *ES[1:])
MX = [t.replace("vídeo", "video").replace("pulsa los botones", "presiona los botones").replace("añádela", "agrégala").replace("en el Mac", "en la Mac").replace("un ratón", "un mouse") for t in ES]
add("es-MX", MX[0], "cull,imágenes,ordenar,elegir,álbum,viaje,importar,cámara,tarjeta,mapa,lector,ráfaga", *MX[1:])

add("pt-BR",
 "Organize sua viagem no iPhone ou iPad. Marque fotos e vídeos com Sim ou Não, compare fotos parecidas e importe da câmera ou do cartão só o que quiser. Grátis, sem conta.",
 "imagens,organizar,escolher,álbum,viagem,importar,câmera,cartão,mapa,leitor,sequência,limpar",
 "Escolha quais fotos e vídeos manter no iPhone ou iPad. Abra uma viagem, um álbum ou alguns dias, marque Sim ou Não e coloque os escolhidos em um álbum. O Louppe é grátis e feito por um fotógrafo.",
 "O Louppe encontra suas viagens pelas datas e pelos lugares das fotos e as mostra em um mapa. Veja uma viagem em uma grade e abra uma foto para vê-la grande. Deslize para o lado para passar pelas fotos, depois, sem tirar o dedo da tela, para cima para Sim ou para baixo para Não, ou toque nos botões Sim e Não. Amplie e alterne entre duas fotos parecidas no mesmo ponto para ver qual está nítida. Os vídeos são reproduzidos no próprio lugar. Dá para desfazer uma marcação.",
 "Conecte uma câmera ou um leitor de cartão e veja as fotos e os vídeos antes de importar qualquer coisa. Marque o que você quer, e o Louppe copia só isso para o app Fotos. Importe RAW e JPEG juntos ou só um deles. O Louppe nunca grava em um cartão ou câmera nem apaga nada neles. Se o cabo se soltar, a próxima importação continua com o restante.",
 "Filtre por marcação, por fotos ou vídeos ou por tipo de arquivo. Se quiser, agrupe fotos parecidas e sequências. Capturas de tela e recibos ficam ocultos até você querer vê-los.",
 "No fim, coloque as escolhidas em ordem e adicione-as a um álbum novo ou existente, ou compartilhe-as por AirDrop, Mensagens e outros apps. A lixeira apaga a foto que você está vendo, e o botão de apagar abaixo da grade leva as fotos marcadas com Não e diz quantas são. Nada é apagado antes de o iOS perguntar, e as fotos apagadas ficam 30 dias entre os itens apagados recentemente.",
 "No iPad, você também pode usar um trackpad, um mouse ou um teclado. Dois dedos no trackpad passam as fotos, F marca Sim, D marca Não, e a barra de menus reúne os comandos.",
 "Suas marcações ficam no seu aparelho, e suas fotos só vão para onde você as compartilha. O Louppe não tem conta, anúncios nem rastreamento e não edita fotos. Ver suas fotos não baixa nada do iCloud. Se você compartilhar uma foto ou reproduzir um vídeo cujo original está só no iCloud, o app Fotos o busca antes na sua própria fototeca. O mapa vem da Apple quando você abre as viagens. O Louppe pergunta uma única vez se você quer compartilhar cinco contagens anônimas e não envia nenhuma sem a sua permissão.",
 "Requer iOS 26 ou iPadOS 26. Câmeras e leitores de cartão são conectados por cabo ou adaptador. A compatibilidade com RAW depende da câmera. As marcações não são sincronizadas com o Louppe no Mac. O app está em inglês.")

add("ja",
 "旅行の写真や動画をiPhoneやiPadで選別。「はい」「いいえ」を付け、似た写真を見比べ、カメラやカードから残すものだけを読み込めます。無料、アカウント不要、広告なし。",
 "整理,アルバム,旅行,読み込み,カメラ,SDカード,連写,類似,セレクト",
 "残しておきたい写真や動画を、iPhoneやiPadで選べます。旅行、アルバム、または数日分を開いて「はい」か「いいえ」を付け、選んだものをアルバムに入れます。Louppeは無料で、写真家が作っています。",
 "Louppeは写真の日付と場所から旅行を見つけ、地図に表示します。旅行をグリッドで一覧し、写真を開くと大きく表示されます。横にスライドして写真を送り、そのまま上へ動かすと「はい」、下へ動かすと「いいえ」が付きます。「はい」「いいえ」のボタンも使えます。拡大したまま、似た2枚を同じ位置で切り替えて、どちらにピントが合っているかを確かめられます。動画はその場で再生できます。付けた印は取り消せます。",
 "カメラやカードリーダーをつなぐと、読み込む前に中の写真と動画を見られます。欲しいものに印を付けると、それだけを「写真」にコピーします。RAWとJPEGは両方でも、片方だけでも読み込めます。カードやカメラには何も書き込まず、中のものを削除することもありません。ケーブルが抜けても、次の読み込みで残りから続けられます。",
 "印、写真か動画か、ファイル形式で絞り込めます。似た写真や連写をまとめて表示することもできます。スクリーンショットやレシートは、見たいと思うまで表示されません。",
 "最後に、選んだ写真を並べ替えて、新しいアルバムまたは既存のアルバムに追加するか、AirDropやメッセージなどのアプリで共有します。ゴミ箱のボタンは表示中の写真を削除します。グリッドの下の削除ボタンは「いいえ」を付けた写真が対象で、枚数も表示します。iOSが確認するまで何も削除されず、削除した写真は30日間「最近削除した項目」に残ります。",
 "iPadでは、トラックパッド、マウス、キーボードも使えます。トラックパッドを2本指でなぞると写真を送れます。Fキーで「はい」、Dキーで「いいえ」が付き、メニューバーにコマンドが並びます。",
 "印はデバイスから出ません。写真が送られるのは、共有した相手だけです。アカウント、広告、トラッキングはなく、写真を編集することもありません。写真を見るだけなら、iCloudからは何もダウンロードしません。オリジナルがiCloudにしかない写真を共有するときや、そのような動画の再生ボタンを押したときは、「写真」が先にご自身のライブラリから取得します。地図は、旅行の画面を開いたときにAppleから読み込まれます。5つの匿名の集計を共有するかどうかを一度だけたずね、同意がなければ何も送信しません。",
 "iOS 26またはiPadOS 26以降が必要です。カメラやカードリーダーはケーブルまたはアダプタで接続します。RAWの対応はカメラによって異なります。印はMac版Louppeと同期しません。アプリの表示は英語です。")

add("zh-Hans",
 "在 iPhone 或 iPad 上整理旅行照片和视频：标记“是”或“否”，对比相似照片，只从相机或存储卡导入想留下的内容。免费，无需账号，没有广告。",
 "整理,相册,旅行,导入,相机,存储卡,读卡器,连拍,相似,清理,地图",
 "在 iPhone 或 iPad 上挑选要保留的照片和视频。打开一次旅行、一个相簿或几天的照片，标记“是”或“否”，再把选中的放进相簿。Louppe 免费，由一位摄影师制作。",
 "Louppe 根据照片的日期和地点找出您的旅行，并显示在地图上。您可以在网格中浏览一次旅行，打开一张照片查看大图。左右滑动切换照片，接着不要抬起手指，上移标记“是”，下移标记“否”，也可以按“是”和“否”按钮。放大后，在同一位置来回切换两张相似的照片，看看哪一张更清晰。视频可以原位播放。标记可以撤销。",
 "连接相机或读卡器，在导入之前先浏览里面的照片和视频。标记想要的内容，Louppe 只把这些复制到“照片”。RAW 和 JPEG 可以一起导入，也可以只导入其中一种。Louppe 从不向存储卡或相机写入，也不会删除其中的任何内容。如果数据线松脱，下次导入会继续处理剩下的内容。",
 "按标记、按照片或视频，或按文件类型筛选。需要时，可以把相似照片和连拍归为一组。截屏和收据会先隐藏，想看时再显示。",
 "完成后，排好所选照片的顺序，添加到新相簿或已有相簿，也可以通过隔空投送、信息和其他 App 共享。废纸篓按钮删除当前显示的照片，网格下方的删除按钮会处理标记为“否”的照片，并显示数量。在 iOS 征求您的同意之前，不会删除任何内容，删除的照片会在“最近删除”中保留 30 天。",
 "在 iPad 上，您还可以使用触控板、鼠标或键盘。双指在触控板上滑动即可切换照片，按 F 标记“是”，按 D 标记“否”，菜单栏中列有各项命令。",
 "您的标记留在设备上，照片只会发送到您共享的地方。Louppe 没有账号、广告或跟踪，也不会编辑照片。浏览照片不会从 iCloud 下载任何内容。如果您共享的照片或点按播放的视频原件只存放在 iCloud 中，“照片”会先从您自己的图库中取回。打开旅行页面时，地图由 Apple 提供。Louppe 只询问一次是否共享五项匿名计数，未经您同意不会发送。",
 "需要 iOS 26 或 iPadOS 26。相机和读卡器通过数据线或转接器连接，RAW 支持取决于相机。标记不会与 Mac 上的 Louppe 同步。App 界面为英文。")

add("hi",
 "iPhone या iPad पर अपनी यात्रा छाँटें। फ़ोटो और वीडियो पर हाँ या नहीं चुनें, मिलती-जुलती फ़ोटो की तुलना करें और कैमरे से सिर्फ़ चुनी हुई चीज़ें लाएँ। मुफ़्त, बिना खाते के।",
 "छँटाई,एल्बम,यात्रा,कैमरा,कार्ड,cull,import,album",
 "iPhone या iPad पर चुनें कि कौन-सी फ़ोटो और वीडियो रखने हैं। कोई यात्रा, एल्बम या कुछ दिन खोलें, हाँ या नहीं चुनें और चुनी हुई फ़ोटो एल्बम में डालें। Louppe मुफ़्त है और इसे एक फ़ोटोग्राफ़र ने बनाया है।",
 "Louppe आपकी फ़ोटो की तारीख़ और जगह से आपकी यात्राएँ ढूँढता है और उन्हें नक्शे पर दिखाता है। किसी यात्रा को ग्रिड में देखें और बड़ा देखने के लिए कोई फ़ोटो खोलें। फ़ोटो बदलने के लिए बगल में स्लाइड करें, फिर उँगली उठाए बिना हाँ के लिए ऊपर या नहीं के लिए नीचे, या हाँ और नहीं बटन दबाएँ। ज़ूम करें और दो मिलती-जुलती फ़ोटो को एक ही जगह पर बदल-बदलकर देखें कि कौन-सी साफ़ है। वीडियो अपनी जगह पर ही चलते हैं। चुनाव वापस भी लिया जा सकता है।",
 "कैमरा या कार्ड रीडर जोड़ें और कुछ भी इंपोर्ट करने से पहले उसकी फ़ोटो और वीडियो देखें। जो चाहिए उन्हें चुनें, Louppe सिर्फ़ उन्हीं को Photos में कॉपी करता है। RAW और JPEG साथ में लाएँ या सिर्फ़ एक। Louppe कार्ड या कैमरे पर कभी कुछ नहीं लिखता और वहाँ से कुछ नहीं हटाता। केबल निकल जाए तो अगला इंपोर्ट बाकी फ़ोटो से आगे बढ़ता है।",
 "अपने चुनाव, फ़ोटो या वीडियो, या फ़ाइल प्रकार के हिसाब से फ़िल्टर करें। चाहें तो मिलती-जुलती फ़ोटो और बर्स्ट को समूह में रखें। स्क्रीनशॉट और रसीदें तब तक छिपी रहती हैं जब तक आप उन्हें देखना न चाहें।",
 "आख़िर में चुनी हुई फ़ोटो को क्रम में लगाएँ और नए या मौजूदा एल्बम में जोड़ें, या AirDrop, Messages और दूसरे ऐप से शेयर करें। ट्रैश बटन सामने दिख रही फ़ोटो हटाता है, और ग्रिड के नीचे का हटाने वाला बटन “नहीं” के निशान वाली फ़ोटो लेता है और उनकी संख्या बताता है। iOS के पूछने से पहले कुछ नहीं हटता, और हटाई गई फ़ोटो 30 दिन तक हाल ही में हटाई गई फ़ोटो में रहती हैं।",
 "iPad पर आप ट्रैकपैड, माउस या कीबोर्ड भी इस्तेमाल कर सकते हैं। ट्रैकपैड पर दो उँगलियों से फ़ोटो बदलें, F से हाँ और D से नहीं चुनें। मेन्यू बार में कमांड मिलते हैं।",
 "आपके चुनाव आपके डिवाइस पर ही रहते हैं, और आपकी फ़ोटो सिर्फ़ वहीं जाती हैं जहाँ आप उन्हें शेयर करते हैं। Louppe में खाता, विज्ञापन या ट्रैकिंग नहीं है और यह किसी फ़ोटो को संपादित नहीं करता। फ़ोटो देखने से iCloud से कुछ डाउनलोड नहीं होता। अगर आप ऐसी फ़ोटो शेयर करते हैं या ऐसा वीडियो चलाते हैं जिसकी मूल फ़ाइल सिर्फ़ iCloud में है, तो Photos पहले उसे आपकी अपनी लाइब्रेरी से लाता है। यात्राएँ खोलने पर नक्शा Apple से आता है। Louppe एक बार पूछता है कि क्या आप पाँच गुमनाम गिनतियाँ शेयर करना चाहते हैं, और आपकी सहमति के बिना कुछ नहीं भेजता।",
 "iOS 26 या iPadOS 26 ज़रूरी है। कैमरा और कार्ड रीडर केबल या अडैप्टर से जुड़ते हैं। RAW का समर्थन कैमरे पर निर्भर है। चुनाव Mac वाले Louppe के साथ सिंक नहीं होते। ऐप अंग्रेज़ी में है।")

add("ar-SA",
 "رتّب صور رحلتك ومقاطعها على iPhone أو iPad. اختر نعم أو لا، وقارن الصور المتشابهة، واستورد ما تريده فقط من الكاميرا أو البطاقة. مجاني وبلا حساب أو إعلانات.",
 "اختيار,ألبوم,رحلة,استيراد,كاميرا,بطاقة,cull,import",
 "اختر الصور ومقاطع الفيديو التي تريد الاحتفاظ بها على iPhone أو iPad. افتح رحلة أو ألبومًا أو بضعة أيام، واختر نعم أو لا، ثم ضع ما اخترته في ألبوم. Louppe مجاني ومن صنع مصوّر.",
 "يجد Louppe رحلاتك من تواريخ صورك وأماكنها ويعرضها على خريطة. تصفّح الرحلة في شبكة وافتح صورة لرؤيتها كبيرة. مرّر جانبيًا للتنقل بين الصور، ثم، دون رفع إصبعك، إلى الأعلى لاختيار نعم أو إلى الأسفل لاختيار لا، أو اضغط زرّي نعم ولا. كبّر وتنقّل بين صورتين متشابهتين عند الموضع نفسه لترى أيهما أوضح. وتعمل مقاطع الفيديو في مكانها. ويمكنك التراجع عن أي علامة.",
 "وصّل كاميرا أو قارئ بطاقات وتصفّح ما فيها من صور وفيديو قبل استيراد أي شيء. ضع علامة على ما تريده، وسينسخ Louppe ذلك فقط إلى تطبيق الصور. استورد RAW وJPEG معًا أو أحدهما فقط. لا يكتب Louppe أبدًا على بطاقة أو كاميرا ولا يحذف منها شيئًا. وإذا انفصل الكابل، يتابع الاستيراد التالي ما تبقّى.",
 "رشّح حسب العلامة أو حسب الصور أو الفيديو أو حسب نوع الملف. ويمكنك جمع الصور المتشابهة واللقطات المتتابعة في مجموعات. تبقى لقطات الشاشة والإيصالات مخفية إلى أن تريد رؤيتها.",
 "في النهاية، رتّب ما اخترته وأضفه إلى ألبوم جديد أو موجود، أو شاركه عبر AirDrop والرسائل وتطبيقات أخرى. يحذف زر سلة المهملات الصورة المعروضة، ويأخذ زر الحذف أسفل الشبكة الصور التي وضعت عليها علامة «لا» ويذكر عددها. لا يُحذف أي شيء قبل أن يسألك iOS، وتبقى الصور المحذوفة 30 يومًا ضمن المحذوفات مؤخرًا.",
 "على iPad يمكنك أيضًا استخدام لوحة تعقّب أو فأرة أو لوحة مفاتيح. مرّر بإصبعين على لوحة التعقّب للتنقل بين الصور، واضغط F لاختيار نعم وD لاختيار لا، وتجد الأوامر في شريط القوائم.",
 "تبقى علاماتك على جهازك، ولا تذهب صورك إلا إلى حيث تشاركها. لا يتضمن Louppe حسابات أو إعلانات أو تتبعًا، ولا يعدّل أي صورة. لا ينزّل تصفّح الصور أي شيء من iCloud. وإذا شاركت صورة أو شغّلت فيديو نسخته الأصلية في iCloud فقط، يجلبها تطبيق الصور أولًا من مكتبتك الخاصة. تأتي الخريطة من Apple عند فتح الرحلات. ويسألك Louppe مرة واحدة إن كنت تريد مشاركة خمسة أعداد مجهولة الهوية، ولا يرسل أيًا منها دون موافقتك.",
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
    # Apple: each keyword longer than two characters. Chinese and Japanese words of two are live on the Mac page.
    if any(w != w.strip() or len(w) < (3 if w.isascii() else 2) for w in words) or len(set(words)) != len(words): bad.append(f"{locale}: keywords")
    bad += [f"{locale}: {w} is in the name or subtitle" for w in words if w in re.findall(r"\w+", SHARED[locale].lower())]
    everything = " ".join(f.values())
    if re.search("[—–]|github|revolut|pocket|android", everything, re.I): bad.append(f"{locale}: a dash or a name that may not be there")
    if len(f["description"].split("\n\n")) != 8: bad.append(f"{locale}: paragraphs")
    if not locale.startswith("en") and not re.search("Englisch|anglais|inglés|inglês|英語|英文|अंग्रेज़ी|بالإنجليزية", f["description"]): bad.append(f"{locale}: does not say that the app is in English")
    print(locale, n)
if set(L) != set(SHARED): bad.append("locales differ from the Mac app's")
print("\n".join(["FAILED"] + bad) if bad else f"ok: {len(L)} languages within Apple's limits")
if not bad: (pathlib.Path(__file__).parent / "listing.json").write_text(json.dumps(L, ensure_ascii=False, indent=1) + "\n")
sys.exit(bool(bad))
