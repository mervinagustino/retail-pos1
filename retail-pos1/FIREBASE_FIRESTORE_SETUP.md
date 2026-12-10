# Retail POS Firebase Firestore Setup Guide

## 1. Integration status

The Retail POS source already contains Firebase integration through `firebase_core`, `firebase_auth`, `cloud_firestore`, and `firebase_messaging`.

The application uses `FIREBASE_ENABLED` as a build-time switch:

- `FIREBASE_ENABLED=true`: initializes Firebase, uses Firebase Auth, reads/writes Firestore, listens for real-time updates, and enables Firebase notifications.
- `FIREBASE_ENABLED=false`: uses the local/offline fallback and does not contact Firebase.

The current source integrates these synchronized areas:

- Owners and store/branch records
- Admin payment requests for branch upgrades, storage subscriptions, and POS add-ons
- Admin module configuration and Owner-side module assignment/toggle synchronization
- POS terminals, employee records, roles, and store settings
- Products, store-scoped inventory, stock transfers, warehouses, and warehouse movements
- Purchasing, suppliers, purchase orders, and supplier invoices
- Gift cheques and gift-cheque transactions
- Accounting journals
- ZKTeco devices, biometric employee links, attendance events, payroll allowances, payroll deductions, and payroll records
- Kiosk orders, notifications, and synchronization events
- Owner-created active store branches and immediately enabled POS terminals
- Owner-scoped all-store or exclusive-store product catalogs, including kg stock values
- Store settings for kiosk display, payment methods, printer template, logo data, and secondary monitor linkage
- Purchase-order receipt and supplier-invoice accounting journal drafts

Important: Firebase is not active in an APK unless the correct native Firebase configuration files are present and the APK is built with `FIREBASE_ENABLED=true`.

## 2. Create the Firebase project

1. Open [https://console.firebase.google.com](https://console.firebase.google.com).
2. Click **Add project**.
3. Use a project ID dedicated to the Retail POS production environment.
4. Enable Google Analytics only if the business requires it.
5. Open the project and record the exact Firebase project ID.

## 3. Enable required Firebase services

In the Firebase Console:

1. Open **Authentication > Sign-in method**.
2. Enable **Email/Password**.
3. Create Firebase Auth users for Admin, Store Owner, and any user who must use Firebase login.
4. Open **Firestore Database > Create database**.
5. Choose production mode. Do not leave the database in test mode.
6. Select the region closest to the primary business location. The Firestore region cannot be changed later.
7. Open **Cloud Messaging** if push notifications are required.

## 4. Create Firebase app registrations

For every Android flavor, register an Android app using the exact Android application ID from the restored Android project:

- Admin flavor
- Owner flavor
- Customer Display flavor, if it will use Firebase

The package/application IDs must exactly match the Gradle `applicationId` for each flavor. Download each generated `google-services.json` file.

Place them at:

```text
android/app/src/admin/google-services.json
android/app/src/owner/google-services.json
android/app/src/customer/google-services.json
```

If the Android project uses different flavor names or application IDs, update the paths and IDs consistently in Gradle and this guide.

Never commit production `google-services.json` files to a public repository.

## 5. Restore the native Flutter/Android project before building

The Dart source alone is not a complete Flutter application. The following must exist before a build can run:

```text
android/
  app/
  build.gradle or build.gradle.kts
  settings.gradle or settings.gradle.kts
  gradle.properties
  gradlew
  gradlew.bat
  local.properties   # generated locally; do not commit secrets
  app/src/admin/google-services.json
  app/src/owner/google-services.json
lib/                       # all imported Dart source files
pubspec.yaml
pubspec.lock
```

The source imports additional project files such as `printer_service.dart`, `routeros_service.dart`, `accounting_models.dart`, `accounting_screen.dart`, `purchasing_models.dart`, `purchasing_screen.dart`, `gift_cheque_models.dart`, `gift_cheque_screen.dart`, `warehouse_models.dart`, and `warehouse_screen.dart`. Restore these files from the canonical project backup before running a production build.

## 6. Install dependencies and verify Firebase configuration

From the project root:

```bash
flutter clean
flutter pub get
flutter doctor -v
find android -name google-services.json -print
```

Confirm that all expected Firebase JSON files belong to the same Firebase project and contain the correct package names.

## 7. Deploy Firestore rules

The repository includes `firestore.rules`. Install the Firebase CLI, authenticate, select the correct project, and deploy only rules first:

```bash
npm install -g firebase-tools
firebase login
firebase projects:list
firebase use YOUR_FIREBASE_PROJECT_ID
firebase deploy --only firestore:rules
```

Review the deployed rules in **Firestore Database > Rules**. Do not use `allow read, write: if true` in production.

## 8. Recommended Firebase Auth claims

The rules use Firebase Auth claims where available:

```json
{
  "admin": true,
  "role": "ADMIN"
}
```

For Owner users, use:

```json
{
  "role": "OWNER",
  "ownerId": "OWNER_DOCUMENT_ID"
}
```

For employee users, use:

```json
{
  "role": "EMPLOYEE",
  "ownerId": "OWNER_DOCUMENT_ID",
  "storeId": "STORE_DOCUMENT_ID"
}
```

Claims must be set through a trusted server or Firebase Admin SDK. Do not let the mobile APK assign its own admin claims.

If the current authentication migration still uses local credentials, keep Firebase disabled until the Auth user-to-owner/store mapping is completed and verified. Enabling Firestore without correct claims should not be used as a production shortcut.

## 9. Firestore data layout

Root collections:

```text
owners/{ownerId}
stores/{storeId}
payment_requests/{requestId}
module_configs/{ownerId}
notifications/{notificationId}
sync_events/{eventId}
```

Store-scoped subcollections:

```text
stores/{storeId}/employees/{employeeId}
stores/{storeId}/roles/{roleId}
stores/{storeId}/pos_terminals/{terminalId}
stores/{storeId}/products/{productId}
stores/{storeId}/store_settings/{settingId}
stores/{storeId}/warehouses/{warehouseId}
stores/{storeId}/warehouse_movements/{movementId}
stores/{storeId}/stock_transfers/{transferId}
stores/{storeId}/stock_adjustments/{adjustmentId}
stores/{storeId}/stock_reconciliations/{reconciliationId}
stores/{storeId}/suppliers/{supplierId}
stores/{storeId}/purchase_orders/{purchaseOrderId}
stores/{storeId}/supplier_invoices/{invoiceId}
stores/{storeId}/accounting_journals/{journalId}
stores/{storeId}/gift_cheques/{giftChequeId}
stores/{storeId}/gift_cheque_transactions/{transactionId}
stores/{storeId}/kiosk_orders/{orderId}
stores/{storeId}/biometric_devices/{deviceId}
stores/{storeId}/biometric_employee_links/{linkId}
stores/{storeId}/attendance_events/{attendanceId}
stores/{storeId}/payroll_allowances/{allowanceId}
stores/{storeId}/payroll_deductions/{deductionId}
stores/{storeId}/payroll_items/{payrollId}
stores/{storeId}/sync_events/{eventId}
stores/{storeId}/store_settings/{settingId}
```

The app also writes certain payroll, attendance, and payment records to root collections for cross-store/admin workflows. Keep the root and nested documents consistent when changing the data model.

## 10. Build Firebase-enabled APKs

Only run these commands after restoring the Android project and placing the correct Firebase files:

```bash
export FLUTTER_BIN=/home/ubuntu/toolchains/flutter/bin/flutter
export FIREBASE_ENABLED=true

$FLUTTER_BIN pub get
$FLUTTER_BIN test
$FLUTTER_BIN build apk --release \
  --flavor admin \
  --dart-define=APP_FLAVOR=admin \
  --dart-define=FIREBASE_ENABLED=true

$FLUTTER_BIN build apk --release \
  --flavor owner \
  --dart-define=APP_FLAVOR=owner \
  --dart-define=FIREBASE_ENABLED=true

$FLUTTER_BIN build apk --release \
  --flavor customer \
  --dart-define=APP_FLAVOR=customer \
  --dart-define=FIREBASE_ENABLED=true
```

For a local/offline fallback build:

```bash
flutter build apk --release --flavor owner \
  --dart-define=APP_FLAVOR=owner \
  --dart-define=FIREBASE_ENABLED=false
```

The Firebase-disabled build is not Firebase-synchronized; it is only a fallback for environments without native Firebase configuration.

The Android project now registers `com.google.gms.google-services` and applies it only when the Gradle property `firebaseEnabled=true` is present. The release script sets this property automatically when both required flavor configuration files exist. This prevents an offline build from failing merely because `google-services.json` is not installed.

## 11. Verification checklist

Before production release:

- Firebase Auth login succeeds for an authorized Admin and Owner.
- Owner sees only stores permitted by `ownerId` and store assignment.
- Admin sees payment requests and can approve/decline them.
- A POS upgrade approval creates only the requested additional terminals.
- An owner-created branch is active immediately and receives its default POS terminals without an admin approval request.
- Adding a POS terminal creates an active terminal record immediately; terminal records include kiosk and secondary-monitor linkage.
- Payment-method and kiosk toggles are saved under the branch `store_settings` collection and are used by POS checkout.
- Receiving a purchase order creates a balanced Inventory/Accounts Payable journal draft; supplier invoices create journal drafts by invoice reference.
- Replaying the same approval does not create duplicates.
- Module toggle changes reach the Owner app in real time.
- Product and stock changes remain scoped to the correct store/branch.
- Warehouse dispatch deducts source stock.
- Destination stock changes only after receipt.
- Receiving the same transfer twice does not increment stock twice.
- Attendance events are idempotent by device/user/time/punch type.
- Payroll allowances, deductions, attendance, payroll status, and payslips are store-scoped.
- Paid and unpaid payroll records are both exportable.
- Firestore rules reject a user reading another owner's store.
- Firestore rules reject client-side admin impersonation.
- Firestore rules reject writes with a mismatched `storeId`.
- Firestore usage, Authentication, and Cloud Messaging are monitored for errors and cost.

## 12. Common problems

### Firebase does not initialize

Check all of the following:

- The APK was built with `FIREBASE_ENABLED=true`.
- The flavor has the correct `google-services.json`.
- The package name matches the Firebase Android app registration.
- The Android Gradle Google Services plugin is configured.
- The device has internet access.

### Owner sees no stores

Check:

- The Firestore `stores.ownerId` equals the authenticated user's owner ID.
- The user has the correct Auth claim or application account mapping.
- Firestore rules permit the query.
- The current store was selected before starting listeners.

### Admin does not see payment requests

Check:

- The Admin Auth user has the admin claim.
- The request was written to `payment_requests`.
- The Admin listener is not filtering by a store ID.
- Firestore rules permit Admin reads.

### Query requires an index

Use the Firestore error link to create the required composite index. The common indexed query is the store sync-event listener ordered by `createdAt`.

## 13. Release safety

Do not announce a Firebase-enabled production release until:

1. The Android project is restored.
2. Flavor-specific Firebase files are installed.
3. Rules are deployed and reviewed.
4. Auth claims are configured.
5. Admin/Owner/payment/stock/payroll tests pass against a staging Firebase project.
6. Production data is backed up and access is verified.
