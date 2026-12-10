# Retail POS Merge Report — 2.9.21+61

## Merge source

Merged `/home/ubuntu/upload/retail-pos-source-2.9(3).zip` into the canonical project folder without overwriting newer payroll, attendance, payslip, Firestore, or Firebase build work.

## Merge precedence

The current canonical files were retained when the ZIP contained an older version:

- `lib/main.dart`
- `lib/hr_payroll_models.dart`
- `lib/hr_payroll_screen.dart`
- `test/hr_payroll_models_test.dart`
- `pubspec.yaml`
- `FIREBASE_FIRESTORE_SETUP.md`
- `firestore.rules`
- `firebase.json`
- `build_release_apks.sh`

The ZIP's supporting Dart source, Android project, Gradle files, and additional regression tests were restored where missing. Supporting model files matched the existing canonical versions.

## Result

- One canonical project folder: `/home/ubuntu/work/retail-pos`
- Missing local Dart imports: 0
- Android project restored
- Firebase/Firestore guide retained
- Firestore rules retained
- Conditional Google Services Gradle integration retained
- Generated Android `.cxx`, `.gradle`, and build directories removed to avoid stale duplicate/generated source state
- Existing historical APKs remain under `release-apks/` as versioned release artifacts, not source duplicates

## Version

```text
2.9.21+61
```

The follow-up owner-side update adds immediate branch creation, active POS registration, all-store/exclusive product scope, kg-to-stock synchronization, synchronized kiosk/payment settings, receipt logo data, terminal display linkage, automatic purchase-receipt journal drafts, and removes Xendit from the payment configuration and UI.

## Validation

Successful static checks in this environment:

- `bash -n build_release_apks.sh`
- `firebase.json` JSON validation
- Firestore rules file presence validation
- Local Dart import completeness check
- Android Gradle file presence check
- Source merge and version verification

Flutter/Dart compilation and APK rebuild were not run in this fork because the current sandbox does not provide `flutter` or `dart` executables. Firebase-enabled builds additionally require flavor-specific `google-services.json` files.
