import AppKit

func rulerDimensionValue(fromPixelLength pixelLength: CGFloat, unit: Unit, screen: NSScreen?) -> CGFloat {
    switch unit {
    case .pixels:
        return pixelLength
    case .millimeters:
        return pixelLength / (screen?.dpmm.width ?? NSScreen.defaultDpmm)
    case .inches:
        return pixelLength / (screen?.dpi.width ?? NSScreen.defaultDpi)
    }
}

func rulerPixelLength(fromDimensionValue dimensionValue: CGFloat, unit: Unit, screen: NSScreen?) -> CGFloat {
    let pixelLength: CGFloat
    switch unit {
    case .pixels:
        pixelLength = dimensionValue
    case .millimeters:
        pixelLength = dimensionValue * (screen?.dpmm.width ?? NSScreen.defaultDpmm)
    case .inches:
        pixelLength = dimensionValue * (screen?.dpi.width ?? NSScreen.defaultDpi)
    }

    return pixelLength.rounded()
}

func rulerDimensionString(
    fromPixelLength pixelLength: CGFloat, unit: Unit, screen: NSScreen?, locale: Locale
) -> String {
    let value = Double(rulerDimensionValue(fromPixelLength: pixelLength, unit: unit, screen: screen))

    switch unit {
    case .pixels:
        return "\(Int(value.rounded()))"
    case .millimeters:
        return value.formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(1)))
    case .inches:
        return value.formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(3)))
    }
}
