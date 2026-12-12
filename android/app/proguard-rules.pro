# Google code scanner (QR pairing): release builds use R8, which strips the scanner's
# internal classes and makes GmsBarcodeScanning.getClient() throw a NullPointerException.
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_code_scanner.** { *; }

# Picovoice Porcupine/Eagle are called by reflection from WakeWordService; keep them from R8.
-keep class ai.picovoice.** { *; }
-dontwarn ai.picovoice.**
