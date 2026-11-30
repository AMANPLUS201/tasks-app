name: Build APK

on:
  workflow_dispatch:
  push:
    branches: [main]

permissions:
  contents: write

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: "17"

      - uses: subosito/flutter-action@v2
        with:
          channel: stable

      - name: Create Flutter project
        run: |
          flutter create --platforms=android --org com.shoghl --project-name shoghl_app app
          cp main.dart app/lib/main.dart

      - name: Add packages
        working-directory: app
        run: flutter pub add flutter_local_notifications:^18.0.1 timezone shared_preferences local_notifier

      - name: Patch Android config for alarms
        run: |
          python3 - <<'PY'
          import os
          # ---- AndroidManifest ----
          p = 'app/android/app/src/main/AndroidManifest.xml'
          s = open(p, encoding='utf-8').read()
          perms = '''<uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>
              <uses-permission android:name="android.permission.VIBRATE"/>
              <uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED"/>
              <uses-permission android:name="android.permission.SCHEDULE_EXACT_ALARM"/>
              <uses-permission android:name="android.permission.USE_FULL_SCREEN_INTENT"/>
              '''
          recv = '''<receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver"/>
                  <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver">
                      <intent-filter>
                          <action android:name="android.intent.action.BOOT_COMPLETED"/>
                          <action android:name="android.intent.action.MY_PACKAGE_REPLACED"/>
                          <action android:name="android.intent.action.QUICKBOOT_POWERON"/>
                          <action android:name="com.htc.intent.action.QUICKBOOT_POWERON"/>
                      </intent-filter>
                  </receiver>
              '''
          s = s.replace('<application', perms + '<application', 1)
          s = s.replace('</application>', recv + '</application>', 1)
          s = s.replace('android:label="shoghl_app"', 'android:label="مهامي ومواعيدي"')
          open(p, 'w', encoding='utf-8').write(s)
          # ---- Gradle desugaring ----
          kts = 'app/android/app/build.gradle.kts'
          grv = 'app/android/app/build.gradle'
          if os.path.exists(kts):
              g = open(kts, encoding='utf-8').read()
              g = g.replace('compileOptions {', 'compileOptions {\n        isCoreLibraryDesugaringEnabled = true', 1)
              g += '\ndependencies {\n    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")\n}\n'
              open(kts, 'w', encoding='utf-8').write(g)
          else:
              g = open(grv, encoding='utf-8').read()
              g = g.replace('compileOptions {', 'compileOptions {\n        coreLibraryDesugaringEnabled true', 1)
              g += "\ndependencies {\n    coreLibraryDesugaring 'com.android.tools:desugar_jdk_libs:2.1.4'\n}\n"
              open(grv, 'w', encoding='utf-8').write(g)
          PY

      - name: Build APK
        working-directory: app
        run: flutter build apk --release

      - name: Publish APK to Releases
        uses: softprops/action-gh-release@v2
        with:
          tag_name: build-${{ github.run_number }}
          name: Tasks app build ${{ github.run_number }}
          files: app/build/app/outputs/flutter-apk/app-release.apk
