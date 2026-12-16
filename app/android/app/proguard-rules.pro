# ML Kit (the vial label reader) finds its parts through Firebase component registrars, which it
# creates by reflection. R8 strips their no-argument constructors in release builds, and the
# text reader then fails to start, so every scan reads nothing. Keep them.
-keep class * implements com.google.firebase.components.ComponentRegistrar { <init>(); }
