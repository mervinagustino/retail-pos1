# Owner Store Update — 2.9.21+61

Implemented in the canonical Retail POS Flutter source:

- Store owners can create active store branches immediately; no admin approval payment request is created for branch registration.
- Branch registration creates active POS-1 or the requested number of active POS terminals and synchronizes them to Firestore.
- POS terminal registration now enables terminals immediately and records kiosk and secondary-monitor linkage flags.
- Products support an `Add product to all stores` option. When disabled, the product is exclusive to the selected branch. Stock remains branch-scoped.
- Weight-based products store kg stock and mirror the kg value into the integer stock quantity used by legacy inventory fields.
- POS kiosk mode defaults to enabled and kiosk/payment settings synchronize under `stores/{storeId}/store_settings`.
- Payment toggles are used by the POS checkout and synchronized to other devices.
- Receipt templates now support header, footer, existing branch address output, and optional small PNG/JPEG base64 logo data. Logo data synchronizes to POS terminals.
- MikroTik RouterOS support remains enabled for RouterOS 7 HTTPS REST and RouterOS 6 API-SSL, with a connection/test-voucher action.
- Purchase-order receiving creates a balanced Inventory debit / Accounts Payable credit journal draft. Supplier invoice saves trigger invoice journal draft generation by reference.
- Xendit was removed from the payment model, settings UI, storage/POS payment forms, and source references. Maya, GCash, manual, cash, gift cheque, and customer-credit flows remain.

The version is `2.9.21+61`.

Static checks passed: shell syntax, Firebase JSON parsing, local Dart import completeness, source delimiter balance, required project-file checks, and zero remaining Xendit references. Flutter/Dart analyze, tests, and APK builds were not executable in this sandbox because `flutter`, `dart`, Gradle, and the Android SDK are unavailable. A Firebase-enabled APK still requires matching flavor-specific `google-services.json` files and deployed production rules.
