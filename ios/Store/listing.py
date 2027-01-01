#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""App Store text for Louppe on iPhone and iPad. Checks Apple's limits and writes listing.json. Exit 1 on any failure.
Name, subtitle, category, age rating and privacy page are shared with the Mac app and are not changed here."""
import json, pathlib, re, sys

L = {}
def add(locale, promo, keywords, *paragraphs):
    L[locale] = dict(promotionalText=promo, keywords=keywords, description="\n\n".join(paragraphs))

EN = ("Too many photos and videos? Mark them Yes or No, compare similar shots, and import only what you want from a camera or card. Free, no account or ads.",
 "Hey, Alex here. I’m a photographer, and I made Louppe to pick the good photos and videos quickly when there are too many. Open a trip, an album or a few days, mark Yes or No, and put your keepers in an album. It’s free.",
 "Louppe finds your trips from the dates and places of your photos and shows them on a map. A calendar opens any other days. Look through a trip in a grid, and hold a photo to mark or delete it without opening it. Tap a photo to see it large. Slide sideways to go through the photos, then, without lifting your finger, up for Yes or down for No, or press the Yes and No buttons. Zoom in and flick between two similar photos at the same spot to see which one is sharp. Videos play in place. Undo takes back a mark.",
 "Connect a camera or card reader and look through its photos and videos before you import anything. Mark the ones you want, and Louppe copies only those to Photos. Import RAW and JPEG together, or only one of them. Many cameras don’t save the place. Louppe can guess it from other photos in your library taken around the same time, so the imported photos and videos join the right trip. Louppe never writes to a card or camera and deletes nothing there. If the cable comes loose, the next import continues with the rest.",
 "Filter by mark, by photos or videos, or by file type, such as RAW, JPEG or MOV. Group similar shots and bursts if you like. Screenshots and receipts stay hidden until you want to see them.",
 "When you’re done, add your picks to a new or existing album, or share them through AirDrop, Messages and other apps. The bin deletes the photo in view. You can also show all the photos you marked No and delete them at once. Nothing is deleted before iOS has asked you, and deleted photos stay in Recently Deleted for 30 days.",
 "On iPad, you can also use a trackpad, a mouse or a keyboard. Two fingers on the trackpad go through the photos, F marks Yes, D marks No, and the menu bar holds the commands.",
 "Your marks stay on your device, and your photos go only where you share them. Louppe has no account, ads or tracking, and never edits a photo. Browsing downloads nothing from iCloud. If you share a photo or tap Play on a video whose original is only in iCloud, Photos fetches it from your own library first. The map comes from Apple when you open Trips. Louppe asks once whether to share five anonymous counts, and sends none unless you agree.",
 "No function is locked. If Louppe saves you time, you can support my work with a tip. A tip of any size unlocks colors, for fun, and nothing else.",
 "Requires iOS 26 or iPadOS 26. Cameras and card readers connect by cable or adapter, and RAW support depends on the camera. Marks don’t sync with Louppe on the Mac.")
add("en-US", EN[0], "cull,select,picker,organizer,album,trip,import,camera,map,card,reader,similar,burst,cleanup,loupe", *EN[1:])
add("en-GB", EN[0], "cull,select,picker,organiser,album,trip,import,camera,map,card,reader,similar,burst,tidy,loupe", *EN[1:])

add("de-DE",
 "Zu viele Fotos und Videos? Markiere sie mit Ja oder Nein und importiere von Kamera oder Karte nur deine Auswahl. Gratis, ohne Konto und Werbung.",
 "bilder,sortieren,auswahl,album,reise,import,kamera,speicherkarte,kartenleser,serienbild,aufräumen",
 "Ich bin Alex, Fotograf. Ich habe Louppe gemacht, um aus zu vielen Fotos und Videos schnell die guten auszuwählen. Öffne eine Reise, ein Album oder ein paar Tage, markiere mit Ja oder Nein und lege deine Auswahl in ein Album. Louppe ist kostenlos.",
 "Louppe findet deine Reisen anhand von Datum und Ort deiner Fotos und zeigt sie auf einer Karte. Andere Tage öffnest du in einem Kalender. Sieh eine Reise im Raster durch und halte ein Foto gedrückt, um es zu markieren oder zu löschen, ohne es zu öffnen. Tippe auf ein Foto, um es groß zu sehen. Wische zur Seite, um die Fotos durchzugehen, dann, ohne den Finger zu heben, nach oben für Ja oder nach unten für Nein, oder drücke die Tasten für Ja und Nein. Zoome hinein und wechsle zwischen zwei ähnlichen Fotos an derselben Stelle, um zu sehen, welches scharf ist. Videos spielen direkt an ihrem Platz. Eine Markierung lässt sich zurücknehmen.",
 "Schließe eine Kamera oder einen Kartenleser an und sieh die Fotos und Videos darauf durch, bevor du etwas importierst. Markiere, was du möchtest, und Louppe kopiert nur das in die Fotos-App. Importiere RAW und JPEG zusammen oder nur eines davon. Viele Kameras speichern keinen Ort. Louppe kann ihn aus anderen Fotos in deiner Mediathek schätzen, die etwa zur selben Zeit entstanden sind. So landen die importierten Fotos und Videos bei der richtigen Reise. Louppe schreibt nie auf eine Karte oder Kamera und löscht dort nichts. Löst sich das Kabel, macht der nächste Import mit dem Rest weiter.",
 "Filtere nach Markierung, nach Fotos oder Videos oder nach Dateityp, etwa RAW, JPEG oder MOV. Auf Wunsch werden ähnliche Bilder und Serien gruppiert. Screenshots und Belege bleiben ausgeblendet, bis du sie sehen möchtest.",
 "Füge deine Auswahl zum Schluss einem neuen oder vorhandenen Album hinzu, oder teile sie über AirDrop, Nachrichten und andere Apps. Der Papierkorb löscht das Foto, das du gerade siehst. Du kannst dir auch alle mit Nein markierten Fotos zeigen lassen und sie auf einmal löschen. Nichts wird gelöscht, bevor iOS dich gefragt hat, und gelöschte Fotos bleiben 30 Tage unter „Zuletzt gelöscht“.",
 "Auf dem iPad kannst du auch Trackpad, Maus oder Tastatur verwenden. Zwei Finger auf dem Trackpad blättern durch die Fotos, F markiert mit Ja, D mit Nein, und die Menüleiste enthält die Befehle.",
 "Deine Markierungen bleiben auf deinem Gerät, und deine Fotos gehen nur dorthin, wo du sie teilst. Louppe hat kein Konto, keine Werbung und kein Tracking und bearbeitet keine Fotos. Beim Durchsehen wird nichts aus iCloud geladen. Teilst du ein Foto oder tippst du bei einem Video auf Wiedergabe und das Original liegt nur in iCloud, holt die Fotos-App es zuerst aus deiner eigenen Mediathek. Die Karte kommt von Apple, wenn du die Reisen öffnest. Louppe fragt einmal, ob du fünf anonyme Zählwerte teilen möchtest, und sendet ohne deine Zustimmung keinen.",
 "Keine Funktion ist gesperrt. Wenn dir Louppe Zeit spart, kannst du meine Arbeit mit einem Trinkgeld unterstützen. Jedes Trinkgeld, egal wie hoch, schaltet Farben frei, nur zum Spaß, und sonst nichts.",
 "Erfordert iOS 26 oder iPadOS 26. Kameras und Kartenleser werden per Kabel oder Adapter verbunden. Welche RAW-Dateien funktionieren, hängt von der Kamera ab. Markierungen werden nicht mit Louppe auf dem Mac synchronisiert. Die App ist auf Englisch.")

add("fr-FR",
 "Trop de photos et de vidéos ? Marquez-les Oui ou Non, et n’importez d’un appareil ou d’une carte que votre sélection. Gratuit, sans compte ni pub.",
 "trier,sélection,album,voyage,importer,appareil,carte,lecteur,rafale,similaire,nettoyer,image",
 "Je m’appelle Alex et je suis photographe. J’ai créé Louppe pour choisir vite les bonnes photos et vidéos quand il y en a trop. Ouvrez un voyage, un album ou quelques jours, marquez Oui ou Non, puis placez votre sélection dans un album. Louppe est gratuit.",
 "Louppe retrouve vos voyages d’après les dates et les lieux de vos photos et les montre sur une carte. Un calendrier ouvre les autres jours. Parcourez un voyage dans une grille et maintenez le doigt sur une photo pour la marquer ou la supprimer sans l’ouvrir. Touchez une photo pour la voir en grand. Glissez sur le côté pour passer d’une photo à l’autre, puis, sans lever le doigt, vers le haut pour Oui ou vers le bas pour Non, ou touchez les boutons Oui et Non. Zoomez et passez d’une photo à une autre semblable au même endroit pour voir laquelle est nette. Les vidéos se lisent sur place. Vous pouvez annuler une marque.",
 "Connectez un appareil photo ou un lecteur de carte et parcourez ses photos et vidéos avant toute importation. Marquez ce que vous voulez garder : Louppe ne copie que cela dans Photos. Importez le RAW et le JPEG ensemble, ou un seul des deux. Beaucoup d’appareils photo n’enregistrent pas le lieu. Louppe peut l’estimer d’après d’autres photos de votre photothèque prises à peu près au même moment, pour que les photos et vidéos importées rejoignent le bon voyage. Louppe n’écrit jamais sur une carte ou un appareil photo et n’y supprime rien. Si le câble se débranche, l’importation suivante reprend avec le reste.",
 "Filtrez par marque, par photos ou vidéos, ou par type de fichier, comme RAW, JPEG ou MOV. Regroupez si vous le souhaitez les vues similaires et les rafales. Les captures d’écran et les reçus restent masqués jusqu’à ce que vous vouliez les voir.",
 "À la fin, ajoutez votre sélection à un album nouveau ou existant, ou partagez-la par AirDrop, Messages et d’autres apps. La corbeille supprime la photo affichée. Vous pouvez aussi afficher toutes les photos marquées Non et les supprimer en une fois. Rien n’est supprimé avant qu’iOS vous ait demandé confirmation, et les photos supprimées restent 30 jours dans les suppressions récentes.",
 "Sur iPad, vous pouvez aussi utiliser un trackpad, une souris ou un clavier. Deux doigts sur le trackpad font défiler les photos, F marque Oui, D marque Non, et la barre des menus contient les commandes.",
 "Vos marques restent sur votre appareil, et vos photos ne vont que là où vous les partagez. Louppe n’a ni compte, ni publicité, ni suivi, et ne retouche aucune photo. Parcourir vos photos ne télécharge rien depuis iCloud. Si vous partagez une photo ou lancez la lecture d’une vidéo dont l’original est seulement dans iCloud, Photos le récupère d’abord dans votre propre photothèque. La carte vient d’Apple quand vous ouvrez les voyages. Louppe vous demande une seule fois si vous voulez partager cinq compteurs anonymes et n’en envoie aucun sans votre accord.",
 "Aucune fonction n’est bloquée. Si Louppe vous fait gagner du temps, vous pouvez soutenir mon travail par un pourboire. Un pourboire, quel que soit son montant, débloque des couleurs, pour le plaisir, et rien d’autre.",
 "Nécessite iOS 26 ou iPadOS 26. Les appareils photo et lecteurs de carte se connectent par câble ou adaptateur. La prise en charge du RAW dépend de l’appareil photo. Les marques ne se synchronisent pas avec Louppe sur Mac. L’app est en anglais.")

ES = ("¿Demasiadas fotos y vídeos? Márcalos con Sí o No, compara tomas parecidas e importa de la cámara o tarjeta solo lo que quieras. Gratis, sin cuenta.",
 "Soy Alex, fotógrafo. Hice Louppe para elegir rápido las buenas fotos y vídeos cuando hay demasiados. Abre un viaje, un álbum o unos días, marca Sí o No y guarda tu selección en un álbum. Louppe es gratis.",
 "Louppe encuentra tus viajes por las fechas y los lugares de tus fotos y los muestra en un mapa. Un calendario abre los demás días. Mira un viaje en una cuadrícula y mantén pulsada una foto para marcarla o eliminarla sin abrirla. Toca una foto para verla en grande. Desliza hacia un lado para pasar las fotos, y luego, sin levantar el dedo, hacia arriba para Sí o hacia abajo para No, o pulsa los botones Sí y No. Amplía y alterna entre dos fotos parecidas en el mismo punto para ver cuál está nítida. Los vídeos se reproducen en su sitio. Puedes deshacer una marca.",
 "Conecta una cámara o un lector de tarjetas y revisa sus fotos y vídeos antes de importar nada. Marca lo que quieras y Louppe copiará solo eso a Fotos. Importa RAW y JPEG juntos, o solo uno de los dos. Muchas cámaras no guardan el lugar. Louppe puede estimarlo a partir de otras fotos de tu fototeca tomadas más o menos a la misma hora, para que las fotos y los vídeos importados queden en el viaje correcto. Louppe nunca escribe en una tarjeta o cámara ni borra nada en ella. Si se suelta el cable, la siguiente importación continúa con el resto.",
 "Filtra por marca, por fotos o vídeos, o por tipo de archivo, como RAW, JPEG o MOV. Si quieres, agrupa las tomas parecidas y las ráfagas. Las capturas de pantalla y los recibos quedan ocultos hasta que quieras verlos.",
 "Al terminar, añade tu selección a un álbum nuevo o existente, o compártela por AirDrop, Mensajes y otras apps. La papelera elimina la foto que estás viendo. También puedes mostrar todas las fotos marcadas con No y eliminarlas de una vez. No se elimina nada antes de que iOS te pregunte, y las fotos eliminadas permanecen 30 días entre las eliminadas recientemente.",
 "En el iPad también puedes usar un trackpad, un ratón o un teclado. Con dos dedos en el trackpad pasas las fotos, F marca Sí, D marca No y la barra de menús reúne los comandos.",
 "Tus marcas se quedan en tu dispositivo y tus fotos solo van adonde las compartes. Louppe no tiene cuentas, anuncios ni seguimiento, y no edita ninguna foto. Ver tus fotos no descarga nada de iCloud. Si compartes una foto o reproduces un vídeo cuyo original solo está en iCloud, Fotos lo obtiene antes de tu propia fototeca. El mapa viene de Apple cuando abres los viajes. Louppe pregunta una sola vez si quieres compartir cinco recuentos anónimos y no envía ninguno si no aceptas.",
 "Ninguna función está bloqueada. Si Louppe te ahorra tiempo, puedes apoyar mi trabajo con una propina. Una propina de cualquier importe desbloquea colores, por diversión, y nada más.",
 "Requiere iOS 26 o iPadOS 26. Las cámaras y los lectores de tarjetas se conectan por cable o adaptador. La compatibilidad con RAW depende de la cámara. Las marcas no se sincronizan con Louppe en el Mac. La app está en inglés.")
add("es-ES", ES[0], "imágenes,ordenar,elegir,álbum,viaje,importar,cámara,tarjeta,mapa,lector,ráfaga,limpiar", *ES[1:])
MX = [t.replace("vídeo", "video").replace("pulsa los botones", "presiona los botones").replace("mantén pulsada", "mantén presionada").replace("cualquier importe", "cualquier monto").replace("añade tu", "agrega tu").replace("en el Mac", "en la Mac").replace("un ratón", "un mouse") for t in ES]
add("es-MX", MX[0], "cull,imágenes,ordenar,elegir,álbum,viaje,importar,cámara,tarjeta,mapa,lector,ráfaga", *MX[1:])

add("pt-BR",
 "Fotos e vídeos demais? Marque Sim ou Não, compare fotos parecidas e importe da câmera ou do cartão só o que quiser. Grátis, sem conta.",
 "imagens,organizar,escolher,álbum,viagem,importar,câmera,cartão,mapa,leitor,sequência,limpar",
 "Sou o Alex, fotógrafo. Fiz o Louppe para escolher rápido as boas fotos e vídeos quando há demais. Abra uma viagem, um álbum ou alguns dias, marque Sim ou Não e coloque os escolhidos em um álbum. O Louppe é grátis.",
 "O Louppe encontra suas viagens pelas datas e pelos lugares das fotos e as mostra em um mapa. Um calendário abre os outros dias. Veja uma viagem em uma grade e mantenha o dedo sobre uma foto para marcá-la ou apagá-la sem abrir. Toque em uma foto para vê-la grande. Deslize para o lado para passar pelas fotos, depois, sem tirar o dedo da tela, para cima para Sim ou para baixo para Não, ou toque nos botões Sim e Não. Amplie e alterne entre duas fotos parecidas no mesmo ponto para ver qual está nítida. Os vídeos são reproduzidos no próprio lugar. Dá para desfazer uma marcação.",
 "Conecte uma câmera ou um leitor de cartão e veja as fotos e os vídeos antes de importar qualquer coisa. Marque o que você quer, e o Louppe copia só isso para o app Fotos. Importe RAW e JPEG juntos ou só um deles. Muitas câmeras não salvam o local. O Louppe pode estimá-lo a partir de outras fotos da sua fototeca tiradas mais ou menos na mesma hora, para que as fotos e os vídeos importados fiquem na viagem certa. O Louppe nunca grava em um cartão ou câmera nem apaga nada neles. Se o cabo se soltar, a próxima importação continua com o restante.",
 "Filtre por marcação, por fotos ou vídeos ou por tipo de arquivo, como RAW, JPEG ou MOV. Se quiser, agrupe fotos parecidas e sequências. Capturas de tela e recibos ficam ocultos até você querer vê-los.",
 "No fim, adicione as escolhidas a um álbum novo ou existente, ou compartilhe-as por AirDrop, Mensagens e outros apps. A lixeira apaga a foto que você está vendo. Você também pode mostrar todas as fotos marcadas com Não e apagá-las de uma vez. Nada é apagado antes de o iOS perguntar, e as fotos apagadas ficam 30 dias entre os itens apagados recentemente.",
 "No iPad, você também pode usar um trackpad, um mouse ou um teclado. Dois dedos no trackpad passam as fotos, F marca Sim, D marca Não, e a barra de menus reúne os comandos.",
 "Suas marcações ficam no seu aparelho, e suas fotos só vão para onde você as compartilha. O Louppe não tem conta, anúncios nem rastreamento e não edita fotos. Ver suas fotos não baixa nada do iCloud. Se você compartilhar uma foto ou reproduzir um vídeo cujo original está só no iCloud, o app Fotos o busca antes na sua própria fototeca. O mapa vem da Apple quando você abre as viagens. O Louppe pergunta uma única vez se você quer compartilhar cinco contagens anônimas e não envia nenhuma sem a sua permissão.",
 "Nenhuma função é bloqueada. Se o Louppe economizar seu tempo, você pode apoiar meu trabalho com uma gorjeta. Uma gorjeta de qualquer valor libera cores, por diversão, e nada mais.",
 "Requer iOS 26 ou iPadOS 26. Câmeras e leitores de cartão são conectados por cabo ou adaptador. A compatibilidade com RAW depende da câmera. As marcações não são sincronizadas com o Louppe no Mac. O app está em inglês.")

add("ja",
 "写真や動画が多すぎる？「はい」「いいえ」を付け、似た写真を見比べ、カメラやカードから残すものだけを読み込めます。無料、アカウント不要、広告なし。",
 "整理,アルバム,旅行,読み込み,カメラ,SDカード,連写,類似,セレクト",
 "写真家のAlexです。多すぎる写真や動画から良いものをすばやく選ぶために、Louppeを作りました。旅行、アルバム、または数日分を開いて「はい」か「いいえ」を付け、選んだものをアルバムに入れます。Louppeは無料です。",
 "Louppeは写真の日付と場所から旅行を見つけ、地図に表示します。ほかの日はカレンダーから開けます。旅行をグリッドで一覧し、写真を長押しすると、開かずに印を付けたり削除したりできます。写真をタップすると大きく表示されます。横にスライドして写真を送り、そのまま上へ動かすと「はい」、下へ動かすと「いいえ」が付きます。「はい」「いいえ」のボタンも使えます。拡大したまま、似た2枚を同じ位置で切り替えて、どちらにピントが合っているかを確かめられます。動画はその場で再生できます。付けた印は取り消せます。",
 "カメラやカードリーダーをつなぐと、読み込む前に中の写真と動画を見られます。欲しいものに印を付けると、それだけを「写真」にコピーします。RAWとJPEGは両方でも、片方だけでも読み込めます。多くのカメラは撮影場所を記録しません。Louppeは、ライブラリにあるほぼ同じ時間に撮ったほかの写真から場所を推定できるので、読み込んだ写真や動画も同じ旅行にまとまります。カードやカメラには何も書き込まず、中のものを削除することもありません。ケーブルが抜けても、次の読み込みで残りから続けられます。",
 "印、写真か動画か、またはRAW、JPEG、MOVなどのファイル形式で絞り込めます。似た写真や連写をまとめて表示することもできます。スクリーンショットやレシートは、見たいと思うまで表示されません。",
 "最後に、選んだ写真を新しいアルバムまたは既存のアルバムに追加するか、AirDropやメッセージなどのアプリで共有します。ゴミ箱のボタンは表示中の写真を削除します。「いいえ」を付けた写真だけを表示して、まとめて削除することもできます。iOSが確認するまで何も削除されず、削除した写真は30日間「最近削除した項目」に残ります。",
 "iPadでは、トラックパッド、マウス、キーボードも使えます。トラックパッドを2本指でなぞると写真を送れます。Fキーで「はい」、Dキーで「いいえ」が付き、メニューバーにコマンドが並びます。",
 "印はデバイスから出ません。写真が送られるのは、共有した相手だけです。アカウント、広告、トラッキングはなく、写真を編集することもありません。写真を見るだけなら、iCloudからは何もダウンロードしません。オリジナルがiCloudにしかない写真を共有するときや、そのような動画の再生ボタンを押したときは、「写真」が先にご自身のライブラリから取得します。地図は、旅行の画面を開いたときにAppleから読み込まれます。5つの匿名の集計を共有するかどうかを一度だけたずね、同意がなければ何も送信しません。",
 "ロックされた機能はありません。Louppeで時間を節約できたら、チップで私の活動を応援していただけます。金額にかかわらず、チップを送ると色を選べるようになります。ちょっとしたお楽しみで、ほかに変わることはありません。",
 "iOS 26またはiPadOS 26以降が必要です。カメラやカードリーダーはケーブルまたはアダプタで接続します。RAWの対応はカメラによって異なります。印はMac版Louppeと同期しません。アプリの表示は英語です。")

add("zh-Hans",
 "照片和视频太多？标记“是”或“否”，对比相似照片，只从相机或存储卡导入想留下的内容。免费，无需账号，没有广告。",
 "整理,相册,旅行,导入,相机,存储卡,读卡器,连拍,相似,清理,地图",
 "我是 Alex，一名摄影师。照片和视频太多时，要快速挑出好的，所以我做了 Louppe。打开一次旅行、一个相簿或几天的照片，标记“是”或“否”，再把选中的放进相簿。Louppe 免费。",
 "Louppe 根据照片的日期和地点找出您的旅行，并显示在地图上。其他日子可以从日历打开。您可以在网格中浏览一次旅行，按住一张照片，无需打开即可标记或删除。轻点照片可查看大图。左右滑动切换照片，接着不要抬起手指，上移标记“是”，下移标记“否”，也可以按“是”和“否”按钮。放大后，在同一位置来回切换两张相似的照片，看看哪一张更清晰。视频可以原位播放。标记可以撤销。",
 "连接相机或读卡器，在导入之前先浏览里面的照片和视频。标记想要的内容，Louppe 只把这些复制到“照片”。RAW 和 JPEG 可以一起导入，也可以只导入其中一种。很多相机不记录拍摄地点。Louppe 可以根据图库中相近时间拍摄的其他照片推测地点，让导入的照片和视频归入对应的旅行。Louppe 从不向存储卡或相机写入，也不会删除其中的任何内容。如果数据线松脱，下次导入会继续处理剩下的内容。",
 "按标记、按照片或视频，或按 RAW、JPEG、MOV 等文件类型筛选。需要时，可以把相似照片和连拍归为一组。截屏和收据会先隐藏，想看时再显示。",
 "完成后，将所选照片添加到新相簿或已有相簿，也可以通过隔空投送、信息和其他 App 共享。废纸篓按钮删除当前显示的照片。您也可以只显示标记为“否”的照片，然后一次全部删除。在 iOS 征求您的同意之前，不会删除任何内容，删除的照片会在“最近删除”中保留 30 天。",
 "在 iPad 上，您还可以使用触控板、鼠标或键盘。双指在触控板上滑动即可切换照片，按 F 标记“是”，按 D 标记“否”，菜单栏中列有各项命令。",
 "您的标记留在设备上，照片只会发送到您共享的地方。Louppe 没有账号、广告或跟踪，也不会编辑照片。浏览照片不会从 iCloud 下载任何内容。如果您共享的照片或点按播放的视频原件只存放在 iCloud 中，“照片”会先从您自己的图库中取回。打开旅行页面时，地图由 Apple 提供。Louppe 只询问一次是否共享五项匿名计数，未经您同意不会发送。",
 "没有任何功能被锁定。如果 Louppe 为您节省了时间，您可以用小费支持我的工作。任意金额的小费都会解锁配色，只为添点乐趣，不会解锁其他内容。",
 "需要 iOS 26 或 iPadOS 26。相机和读卡器通过数据线或转接器连接，RAW 支持取决于相机。标记不会与 Mac 上的 Louppe 同步。App 界面为英文。")

add("hi",
 "बहुत ज़्यादा फ़ोटो और वीडियो? हाँ या नहीं चुनें, मिलती-जुलती फ़ोटो की तुलना करें और कैमरे से सिर्फ़ चुनी हुई चीज़ें लाएँ। मुफ़्त, बिना खाते के।",
 "छँटाई,एल्बम,यात्रा,कैमरा,कार्ड,cull,import,album",
 "मैं Alex हूँ, एक फ़ोटोग्राफ़र। मैंने Louppe इसलिए बनाया कि बहुत सारी फ़ोटो और वीडियो में से अच्छी चीज़ें जल्दी चुनी जा सकें। कोई यात्रा, एल्बम या कुछ दिन खोलें, हाँ या नहीं चुनें और चुनी हुई फ़ोटो एल्बम में डालें। Louppe मुफ़्त है।",
 "Louppe आपकी फ़ोटो की तारीख़ और जगह से आपकी यात्राएँ ढूँढता है और उन्हें नक्शे पर दिखाता है। बाकी दिन कैलेंडर से खुलते हैं। किसी यात्रा को ग्रिड में देखें और किसी फ़ोटो को दबाए रखकर उसे खोले बिना ही हाँ या नहीं चुनें या उसे हटाएँ। बड़ा देखने के लिए फ़ोटो पर टैप करें। फ़ोटो बदलने के लिए बगल में स्लाइड करें, फिर उँगली उठाए बिना हाँ के लिए ऊपर या नहीं के लिए नीचे, या हाँ और नहीं बटन दबाएँ। ज़ूम करें और दो मिलती-जुलती फ़ोटो को एक ही जगह पर बदल-बदलकर देखें कि कौन-सी साफ़ है। वीडियो अपनी जगह पर ही चलते हैं। चुनाव वापस भी लिया जा सकता है।",
 "कैमरा या कार्ड रीडर जोड़ें और कुछ भी इंपोर्ट करने से पहले उसकी फ़ोटो और वीडियो देखें। जो चाहिए उन्हें चुनें, Louppe सिर्फ़ उन्हीं को Photos में कॉपी करता है। RAW और JPEG साथ में लाएँ या सिर्फ़ एक। कई कैमरे जगह दर्ज नहीं करते। Louppe आपकी लाइब्रेरी में लगभग उसी समय ली गई दूसरी फ़ोटो से जगह का अनुमान लगा सकता है, ताकि इंपोर्ट की गई फ़ोटो और वीडियो सही यात्रा में आएँ। Louppe कार्ड या कैमरे पर कभी कुछ नहीं लिखता और वहाँ से कुछ नहीं हटाता। केबल निकल जाए तो अगला इंपोर्ट बाकी फ़ोटो से आगे बढ़ता है।",
 "अपने चुनाव, फ़ोटो या वीडियो, या RAW, JPEG और MOV जैसे फ़ाइल प्रकार के हिसाब से फ़िल्टर करें। चाहें तो मिलती-जुलती फ़ोटो और बर्स्ट को समूह में रखें। स्क्रीनशॉट और रसीदें तब तक छिपी रहती हैं जब तक आप उन्हें देखना न चाहें।",
 "आख़िर में चुनी हुई फ़ोटो नए या मौजूदा एल्बम में जोड़ें, या AirDrop, Messages और दूसरे ऐप से शेयर करें। ट्रैश बटन सामने दिख रही फ़ोटो हटाता है। आप “नहीं” के निशान वाली सारी फ़ोटो एक साथ देखकर उन्हें एक ही बार में भी हटा सकते हैं। iOS के पूछने से पहले कुछ नहीं हटता, और हटाई गई फ़ोटो 30 दिन तक हाल ही में हटाई गई फ़ोटो में रहती हैं।",
 "iPad पर आप ट्रैकपैड, माउस या कीबोर्ड भी इस्तेमाल कर सकते हैं। ट्रैकपैड पर दो उँगलियों से फ़ोटो बदलें, F से हाँ और D से नहीं चुनें। मेन्यू बार में कमांड मिलते हैं।",
 "आपके चुनाव आपके डिवाइस पर ही रहते हैं, और आपकी फ़ोटो सिर्फ़ वहीं जाती हैं जहाँ आप उन्हें शेयर करते हैं। Louppe में खाता, विज्ञापन या ट्रैकिंग नहीं है और यह किसी फ़ोटो को संपादित नहीं करता। फ़ोटो देखने से iCloud से कुछ डाउनलोड नहीं होता। अगर आप ऐसी फ़ोटो शेयर करते हैं या ऐसा वीडियो चलाते हैं जिसकी मूल फ़ाइल सिर्फ़ iCloud में है, तो Photos पहले उसे आपकी अपनी लाइब्रेरी से लाता है। यात्राएँ खोलने पर नक्शा Apple से आता है। Louppe एक बार पूछता है कि क्या आप पाँच गुमनाम गिनतियाँ शेयर करना चाहते हैं, और आपकी सहमति के बिना कुछ नहीं भेजता।",
 "कोई भी सुविधा लॉक नहीं है। अगर Louppe आपका समय बचाता है, तो आप टिप देकर मेरे काम में मदद कर सकते हैं। किसी भी रकम की टिप से रंग चुनने का विकल्प खुलता है, सिर्फ़ मज़े के लिए, और कुछ नहीं।",
 "iOS 26 या iPadOS 26 ज़रूरी है। कैमरा और कार्ड रीडर केबल या अडैप्टर से जुड़ते हैं। RAW का समर्थन कैमरे पर निर्भर है। चुनाव Mac वाले Louppe के साथ सिंक नहीं होते। ऐप अंग्रेज़ी में है।")

add("ar-SA",
 "صور ومقاطع فيديو كثيرة جدًا؟ اختر نعم أو لا، وقارن الصور المتشابهة، واستورد ما تريده فقط من الكاميرا أو البطاقة. مجاني وبلا حساب أو إعلانات.",
 "اختيار,ألبوم,رحلة,استيراد,كاميرا,بطاقة,cull,import",
 "أنا Alex، مصوّر. صنعت Louppe لاختيار الجيد بسرعة من بين صور ومقاطع فيديو كثيرة جدًا. افتح رحلة أو ألبومًا أو بضعة أيام، واختر نعم أو لا، ثم ضع ما اخترته في ألبوم. Louppe مجاني.",
 "يجد Louppe رحلاتك من تواريخ صورك وأماكنها ويعرضها على خريطة. ويمكنك فتح الأيام الأخرى من التقويم. تصفّح الرحلة في شبكة، واضغط مطوّلًا على صورة لوضع علامة عليها أو حذفها دون فتحها. اضغط على صورة لرؤيتها كبيرة. مرّر جانبيًا للتنقل بين الصور، ثم، دون رفع إصبعك، إلى الأعلى لاختيار نعم أو إلى الأسفل لاختيار لا، أو اضغط زرّي نعم ولا. كبّر وتنقّل بين صورتين متشابهتين عند الموضع نفسه لترى أيهما أوضح. وتعمل مقاطع الفيديو في مكانها. ويمكنك التراجع عن أي علامة.",
 "وصّل كاميرا أو قارئ بطاقات وتصفّح ما فيها من صور وفيديو قبل استيراد أي شيء. ضع علامة على ما تريده، وسينسخ Louppe ذلك فقط إلى تطبيق الصور. استورد RAW وJPEG معًا أو أحدهما فقط. كثير من الكاميرات لا يحفظ المكان. يستطيع Louppe تقديره من صور أخرى في مكتبتك التُقطت في وقت قريب، فتنضم الصور ومقاطع الفيديو المستوردة إلى الرحلة الصحيحة. لا يكتب Louppe أبدًا على بطاقة أو كاميرا ولا يحذف منها شيئًا. وإذا انفصل الكابل، يتابع الاستيراد التالي ما تبقّى.",
 "رشّح حسب العلامة أو حسب الصور أو الفيديو أو حسب نوع الملف، مثل RAW وJPEG وMOV. ويمكنك جمع الصور المتشابهة واللقطات المتتابعة في مجموعات. تبقى لقطات الشاشة والإيصالات مخفية إلى أن تريد رؤيتها.",
 "في النهاية، أضف ما اخترته إلى ألبوم جديد أو موجود، أو شاركه عبر AirDrop والرسائل وتطبيقات أخرى. يحذف زر سلة المهملات الصورة المعروضة. ويمكنك أيضًا عرض كل الصور التي وضعت عليها علامة «لا» وحذفها دفعة واحدة. لا يُحذف أي شيء قبل أن يسألك iOS، وتبقى الصور المحذوفة 30 يومًا ضمن المحذوفات مؤخرًا.",
 "على iPad يمكنك أيضًا استخدام لوحة تعقّب أو فأرة أو لوحة مفاتيح. مرّر بإصبعين على لوحة التعقّب للتنقل بين الصور، واضغط F لاختيار نعم وD لاختيار لا، وتجد الأوامر في شريط القوائم.",
 "تبقى علاماتك على جهازك، ولا تذهب صورك إلا إلى حيث تشاركها. لا يتضمن Louppe حسابات أو إعلانات أو تتبعًا، ولا يعدّل أي صورة. لا ينزّل تصفّح الصور أي شيء من iCloud. وإذا شاركت صورة أو شغّلت فيديو نسخته الأصلية في iCloud فقط، يجلبها تطبيق الصور أولًا من مكتبتك الخاصة. تأتي الخريطة من Apple عند فتح الرحلات. ويسألك Louppe مرة واحدة إن كنت تريد مشاركة خمسة أعداد مجهولة الهوية، ولا يرسل أيًا منها دون موافقتك.",
 "لا توجد أي وظيفة مقفلة. إذا وفّر لك Louppe الوقت، يمكنك دعم عملي بإكرامية. أي إكرامية، مهما كان مبلغها، تفتح لك اختيار الألوان، للمرح فقط، ولا شيء غير ذلك.",
 "يتطلب iOS 26 أو iPadOS 26. تتصل الكاميرات وقارئات البطاقات بكابل أو محوّل، ويعتمد دعم RAW على الكاميرا. لا تتزامن العلامات مع Louppe على Mac. واجهة التطبيق بالإنجليزية.")

# Shared with the Mac app, as they are in App Store Connect on 26 December 2026. Apple already indexes these words.
SHARED = {"en-US": "Louppe: Photo Culling & Viewer Rate & sort RAW, JPEG, video", "en-GB": "Louppe: Photo Culling & Viewer Rate & sort RAW, JPEG, video",
 "de-DE": "Louppe: Fotos aussortieren RAW, JPEG & Video bewerten", "fr-FR": "Louppe : tri photo et RAW Visionneuse JPEG et vidéo",
 "es-ES": "Louppe: Selección de fotos Visor RAW, JPEG y vídeo", "es-MX": "Louppe: Selección de fotos Visor RAW, JPEG y video",
 "pt-BR": "Louppe: Seleção de fotos Avalie RAW, JPEG e vídeo", "ja": "Louppe: 写真選別・画像ビューア RAW+JPEGペア・動画を選別",
 "zh-Hans": "Louppe：照片筛选与 RAW 看图 JPEG 配对、照片与视频选片", "hi": "Louppe: फ़ोटो चयन RAW, JPEG और वीडियो देखें", "ar-SA": "Louppe: فرز الصور عرض RAW وJPEG والفيديو"}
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
    if len(f["description"].split("\n\n")) != 9: bad.append(f"{locale}: paragraphs")
    if not locale.startswith("en") and not re.search("Englisch|anglais|inglés|inglês|英語|英文|अंग्रेज़ी|بالإنجليزية", f["description"]): bad.append(f"{locale}: does not say that the app is in English")
    print(locale, n)
if set(L) != set(SHARED): bad.append("locales differ from the Mac app's")
print("\n".join(["FAILED"] + bad) if bad else f"ok: {len(L)} languages within Apple's limits")
if not bad: (pathlib.Path(__file__).parent / "listing.json").write_text(json.dumps(L, ensure_ascii=False, indent=1) + "\n")
sys.exit(bool(bad))
