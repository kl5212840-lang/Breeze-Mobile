const minNavigationTransparency = 2;
const maxNavigationTransparency = 50;
const defaultNavigationTransparency = maxNavigationTransparency;
const defaultGlassRefractionStrength = 70;

int normalizeNavigationTransparency(Object? value) => value is int
    ? value.clamp(minNavigationTransparency, maxNavigationTransparency)
    : defaultNavigationTransparency;

int normalizeGlassRefractionStrength(Object? value) =>
    value is int ? value.clamp(0, 100) : defaultGlassRefractionStrength;

const _transparencyRange =
    maxNavigationTransparency - minNavigationTransparency;

// Stored settings increase transparency; the UI increases the glass tint.
int navigationGlassTintPercent(int transparency) =>
    ((maxNavigationTransparency -
                normalizeNavigationTransparency(transparency)) *
            100 /
            _transparencyRange)
        .round();

int navigationTransparencyForGlassTint(double percent) =>
    maxNavigationTransparency -
    (percent.clamp(0.0, 100.0) * _transparencyRange / 100).round();
