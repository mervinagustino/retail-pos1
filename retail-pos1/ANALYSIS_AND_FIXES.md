# Pagsusuri at mga pagbabago sa Retail POS

## Produkto at branch inventory

Sa paggawa o pag-edit ng produkto, sinusuri ng app ang `PRODUCTS_EDIT` permission. May pagpipilian na i-share ang catalog sa lahat ng branch o limitahan ito sa isang branch. Magkahiwalay ang stocks ng bawat branch at maaari silang bilang ng piraso o timbang sa kilo.

Hindi awtomatikong inililipat sa lahat ng branch ang opening stock kapag all-store ang catalog. Magsisimula sa zero ang branch na wala pang nakatalang quantity. Ang lumang produktong wala pang branch-stock map ay gumagamit muna ng dati nitong global quantity. Maglagay ng branch opening balance bago umasa sa mahigpit na branch-level inventory.

## POS units, discount, tax, at lock

Ang wholesale pack o bundle ay kino-convert sa base pieces bago magbawas ng inventory. May hiwalay na kilogram path para sa timbang at presyo kada kilo. Hindi pa suportado sa iisang product record ang sabayang retail-piece at wholesale-pack mode sa parehong POS session; gumamit ng magkahiwalay na product records kung kailangan ang dalawang mode at panatilihing tugma ang stock.

Nagsisilbing reusable rate ang Discount at Tax pages. Umiiral lang ang product discount kapag naka-assign ito sa item. Ina-apply muna ang product discount; saka ginagamit ang aktibong Senior/PWD discount sa natitirang subtotal. Kinukuwenta ang buwis pagkatapos ng discount. Ang inclusive tax ay kinukuha mula sa presyo; ang exclusive tax ay idinadagdag.

Sine-save ng cart snapshot ang cart, customer, branch, order type, active at parked tickets, at kiosk order. Nagla-lock ang POS kapag nag-background o naging inactive ang app, kapag manu-manong ni-lock, o matapos ang inactivity timeout. PIN o card ang kailangan para mag-unlock. Sine-save rin ang snapshot pagkatapos ng unlock para hindi maibalik ang lumang lock state.

## Loyalty customers at secondary display

Nagsi-sync sa Firestore ang loyalty profiles at category assignment sa ilalim ng branch. Nakikinig din ang app sa category changes sa Firestore. Hindi isinasama sa cloud customer payload ang optional customer password/PIN.

Nagbabago ang secondary display kasabay ng main POS state habang nakakonekta ito. Hindi nito ginagarantiya ang display sa hiwalay na device kapag walang koneksyon dito.

## Barcode labels at weighing scale

Kasama sa label ang store name, address, barcode value at nababasang barcode number. Ipinapakita ng weighed-item label ang kg, presyo kada kg at kabuuang halaga. May live label preview din sa scale screen.

Ang Add to POS ay nagta-target sa active cart bilang default; maaari ring pumili ng parked ticket. Ipinapakita ng UI ang kasalukuyang target. Kailangan ng compatible label printer. Hindi tinatanggap ng built-in receipt-printer bridge ang TSPL/ZPL label commands.

## Inventory alerts at sales reports

May buwanang report para sa low-stock alerts, best sellers, low-moving products at mga produktong walang order ngayong buwan. Branch at kasalukuyang calendar month ang batayan. Naka-default ang low-stock threshold sa 5 pcs o mas mababa, o 2.000 kg o mas mababa. Naka-default sa 2 pcs o 2 kg ang low-moving threshold.

Gross item value bago diskuwento at buwis ang ipinapakita dahil walang product-level net tax at discount allocation ang lumang sale-line format. Piece-based pa rin ang manual receiving, adjustment, reconciliation at transfer; huwag gamitin ang mga screen na iyon para mag-update ng kg stock.

## Supplier purchase orders at invoices

Bawat PO at invoice ay may print, CSV at PDF action. Ang PO print ay nagpapakita ng ordered quantity. Hiwalay ang received-items summary at nagpapakita ng kasalukuyang cumulative received quantity. Hindi pa nagtatago ang data model ng hiwalay na detalye para sa bawat partial-receipt transaction; kaya hindi nito maipi-print ang bawat partial receipt bilang magkakahiwalay na dokumento. Ang summary amount ay nakabatay sa kasalukuyang PO line costs at prorated discount/tax, kaya hindi ito kapalit ng supplier invoice o accounting record.

Ginagamit ng PO printer ang nakatalang currency code. Kasama na sa invoice export ang Notes sa tamang column, naka-align ang PO summary rows sa 15-column CSV/PDF table, at may error message kapag pumalya ang paggawa o pag-save ng export.

CSV ay mabubuksan sa Excel; hindi gumagawa ang app ng XLSX workbook. Android Storage Access Framework ang nagbubukas ng save picker para sa Downloads, shared storage o SD card. May app-private export copy kung kanselahin ang picker. Ipinapalagay ng supplier invoice model ang PHP dahil wala itong sariling currency field.

## Firestore sync at lokal na recovery

Naka-enable ang Firestore persistence. Bago makumpleto ang sale, kailangang maisulat muna ito sa lokal na `transactions.jsonl` journal. Kapag pumalya ang lokal na pagsulat, hindi itutuloy ang sale o ang stock, shift at loyalty mutations. Gumagamit na ang sale ng collision-resistant ID, at pinipigilan ng guard ang sabayang completion ng parehong cart.

Naka-save sa app documents ang Firestore outbox at pinapalitan ang file sa pamamagitan ng temporary file. Nagre-retry ang flush at local sale-journal load kada 30 segundo. Pinagsasama ng startup loader ang nasa disk at bagong in-memory entries para hindi mawala ang pending write habang naglo-load. May local acknowledgement ang cloud sales. Hindi inaalis sa outbox ang sale hangga't hindi matagumpay ang acknowledgement write. Deterministic ang sync-event document ID para hindi dumoble ang event kapag nag-retry matapos ang partial failure. Inalis ang `systemTemp` fallback sa pangunahing sale journal at outbox path; kung hindi ma-access ang app storage, maaaring pumalya ang sale sa halip na umasa sa pansamantalang lokasyon.

Kapag offline o nawalan ng kuryente, lokal na journal at outbox ang naghihintay ng reconnect. Gumagana lamang ito habang nananatili ang app data sa device. Hindi nito maibabalik ang datos kapag na-uninstall ang app, na-clear ang Android app storage, nasira ang device, o corrupt ang storage. Panatilihin ang hiwalay na backup.

Hindi pa dumadaan sa outbox ang lahat ng direktang Firestore writes. Nakatali rin sa naka-enqueue na actor account ang pending write; maaaring manatiling naka-hold ito kapag ibang account ang nag-login. Suriin ang pending synchronization pagkatapos magpalit ng account o branch.

## Mga natitirang release risk

Nananatili sa Firestore payload ang plaintext employee passwords dahil ginagamit pa ito ng kasalukuyang employee login. Palitan ng Firebase Authentication o server-verified credential migration bago gamitin sa production. Hindi ligtas na basta tanggalin ang field dahil masisira ang lumang login.

Sinusuri ng client ang `PRODUCTS_EDIT`, ngunit hindi pa ipinapatupad ng Firestore rules ang employee-level product permissions. May store-owner/admin rules, pero kailangan pa rin ang server-side role enforcement.

Hindi pa weight-aware ang manual inventory receiving, adjustment, reconciliation at transfer. Kailangan ding magplano ng opening-balance migration para sa legacy global stock bago ang multi-branch rollout.

Kailangan pa ng accounting review ang refund workflow para sa payment-channel at tax reversals. May manager authorization, ngunit hindi nito pinatutunayan ang tamang accounting policy. Ang kiosk ay counter-claim flow; hindi pa naka-enable ang Maya o digital-wallet kiosk payment. Hindi rin makakapag-order sa kiosk ng produktong kailangang timbangin dahil wala itong scale input.

## Mga pagsusuring naisagawa

Na-format ang lahat ng Dart file sa `lib/` at `test/`; ang huling format check ay walang kailangang baguhin. Nakapasa ang Tree-sitter syntax parse sa 20 Dart files na walang error. Nakapasa sa `dart analyze` ang dependency-free `purchasing_models.dart`. Pumasa rin ang `bash -n build_release_apks.sh` at valid JSON ang `firebase.json`.

May regression assertions para sa weighted sale JSON recovery at iba pang model behavior. Hindi na-run ang Flutter test suite, buong Flutter analyzer o APK build dahil wala sa sandbox ang Flutter SDK at resolved Flutter package configuration.
