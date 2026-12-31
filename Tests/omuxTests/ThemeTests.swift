import AppKit
import SwiftUI
import XCTest
@testable import omux

final class ThemeTests: XCTestCase {
    func testEveryThemeHasSixteenColours() {
        for theme in Theme.allCases { XCTAssertEqual(theme.palette.count, 16, theme.label) }
    }

    func testVesperIsDark() {
        XCTAssertTrue(Theme.darkThemes.contains(.vesper))
        XCTAssertEqual(Theme.vesper.label, "Vesper")
    }

    func testResolveManualIgnoresSystemAppearance() {
        XCTAssertEqual(
            Theme.resolve(followSystem: false, manual: Theme.dracula.rawValue, dark: Theme.nord.rawValue,
                          light: Theme.githubLight.rawValue, systemIsDark: false),
            .dracula
        )
        XCTAssertEqual(
            Theme.resolve(followSystem: false, manual: Theme.solarizedLight.rawValue, dark: Theme.nord.rawValue,
                          light: Theme.githubLight.rawValue, systemIsDark: true),
            .solarizedLight
        )
        XCTAssertEqual(
            Theme.resolve(followSystem: false, manual: "nonexistent", dark: Theme.nord.rawValue,
                          light: Theme.githubLight.rawValue, systemIsDark: false),
            .black
        )
    }

    func testResolveFollowsSystemAppearance() {
        XCTAssertEqual(
            Theme.resolve(followSystem: true, manual: Theme.light.rawValue, dark: Theme.catppuccin.rawValue,
                          light: Theme.catppuccinLatte.rawValue, systemIsDark: true),
            .catppuccin
        )
        XCTAssertEqual(
            Theme.resolve(followSystem: true, manual: Theme.black.rawValue, dark: Theme.catppuccin.rawValue,
                          light: Theme.catppuccinLatte.rawValue, systemIsDark: false),
            .catppuccinLatte
        )
    }

    func testResolveFallsBackWhenPolarityMismatches() {
        XCTAssertEqual(
            Theme.resolve(followSystem: true, manual: Theme.black.rawValue, dark: Theme.light.rawValue,
                          light: Theme.githubLight.rawValue, systemIsDark: true),
            .black
        )
        XCTAssertEqual(
            Theme.resolve(followSystem: true, manual: Theme.black.rawValue, dark: Theme.dracula.rawValue,
                          light: Theme.dracula.rawValue, systemIsDark: false),
            .light
        )
    }

    func testCounterpartPairsMatchingThemes() {
        XCTAssertEqual(Theme.catppuccin.counterpart, .catppuccinLatte)
        XCTAssertEqual(Theme.catppuccinLatte.counterpart, .catppuccin)
        XCTAssertEqual(Theme.solarizedDark.counterpart, .solarizedLight)
        XCTAssertEqual(Theme.solarizedLight.counterpart, .solarizedDark)
        XCTAssertEqual(Theme.midnight.counterpart, .githubLight)
        XCTAssertEqual(Theme.githubLight.counterpart, .midnight)
        XCTAssertEqual(Theme.dracula.counterpart, .light)
        XCTAssertEqual(Theme.light.counterpart, .black)
    }

    /// Line counts, file letters and "waiting" are written in the status colours at 10 points.
    func testStatusColorsCanBeReadAsSmallText() throws {
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: look))
            func luminance(_ color: Color) -> CGFloat {
                var sum: CGFloat = 0
                appearance.performAsCurrentDrawingAppearance {
                    let c = NSColor(color).usingColorSpace(.sRGB) ?? .clear
                    for (part, weight) in [(c.redComponent, 0.2126), (c.greenComponent, 0.7152), (c.blueComponent, 0.0722)] {
                        sum += weight * (part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4))
                    }
                }
                return sum
            }
            for colors in [Palette.Colors.usual, .safe] {
                for (name, color) in [("working", colors.working), ("needs", colors.needs), ("done", colors.done),
                                      ("error", colors.error), ("agent", colors.agent), ("hint", WorkspaceStyle.faint)] {
                    for surface in [WorkspaceStyle.background, WorkspaceStyle.navigation] {
                        let (a, b) = (luminance(color), luminance(surface))
                        XCTAssertGreaterThan((max(a, b) + 0.05) / (min(a, b) + 0.05), 4.5, "\(name) in \(look.rawValue)")
                    }
                }
            }
        }
    }

    func testSystemAppearanceDetectsAquaAndDarkAqua() {
        XCTAssertTrue(SystemAppearance.isDark(NSAppearance(named: .darkAqua)))
        XCTAssertFalse(SystemAppearance.isDark(NSAppearance(named: .aqua)))
    }
}
