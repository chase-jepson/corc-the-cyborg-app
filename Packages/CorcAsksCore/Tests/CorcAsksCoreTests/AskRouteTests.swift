import Foundation
import OrchestrationCore
import XCTest
@testable import CorcAsksCore

/// Step 6 A1 #8: every route maps to an existing `AutomationBannerAction` through the cell's own dispatch, or to a
/// named place, by an exhaustive switch; a banner ask offers exactly the banner's own actions.
final class AskRouteTests: XCTestCase {
  func testEveryAskBannerFixtureMakesAnAsk() {
    for fixture in PaneAutomationBannerFixture.all {
      XCTAssertEqual(CorcAskFeed.asks(from: Ask.showing(fixture.banner)).count, 1, fixture.name)
    }
  }

  func testABannerAskOffersExactlyTheBannersOwnActions() throws {
    for fixture in PaneAutomationBannerFixture.all {
      let ask = try XCTUnwrap(Ask.only(Ask.showing(fixture.banner)), fixture.name)
      let offered = ask.buttons.compactMap { button -> AutomationBannerAction? in
        guard case .banner(let pane, let source, let action) = button.route else { return nil }
        XCTAssertEqual(pane, Ask.api, fixture.name)
        XCTAssertEqual(source, fixture.banner.source, fixture.name)
        return action
      }
      let own = fixture.banner.buttons.map(\.action)
      XCTAssertEqual(offered.count, own.count, fixture.name)
      XCTAssertTrue(offered.allSatisfy(own.contains) && own.allSatisfy(offered.contains), "\(fixture.name): \(offered) vs \(own)")
      XCTAssertEqual(ask.buttons.filter { $0.role == .yes }.count, 1, fixture.name)
      XCTAssertEqual(ask.buttons.filter { $0.role == .no }.count, 1, fixture.name)
      let nonBanner = ask.buttons.filter { if case .banner = $0.route { false } else { true } }.map(\.route)
      XCTAssertTrue(
        nonBanner.allSatisfy { $0 == .focusPane(Ask.api) || $0 == .later || $0 == .dismiss },
        "\(fixture.name): only Show, Later or Dismiss beside the banner's own: \(nonBanner)")
    }
  }

  func testTheBackgroundProcessesAskGivesRotateAnywayAndCancelRotation() throws {
    let fixture = try XCTUnwrap(PaneAutomationBannerFixture.all.first { $0.name == "rotation.backgroundProcesses" })
    let ask = try XCTUnwrap(Ask.only(Ask.showing(fixture.banner)))
    XCTAssertEqual(ask.buttons.map(\.label), ["Rotate anyway", "Cancel rotation"])
    XCTAssertEqual(ask.buttons.map(\.route), [Ask.onBanner(.rotateAnyway), Ask.onBanner(.cancelRotation)])
  }

  func testALimitAskIncludesTurnOnUsageWhenTheBannerHasIt() throws {
    for name in ["limit.resumes", "limit.everyChoice"] {
      let fixture = try XCTUnwrap(PaneAutomationBannerFixture.all.first { $0.name == name })
      let ask = try XCTUnwrap(Ask.only(Ask.showing(fixture.banner)))
      XCTAssertTrue(ask.buttons.contains { $0.route == Ask.onBanner(.turnOnUsage, source: .limit) }, name)
    }
  }

  func testABannerRouteUsesTheCellsOwnDispatch() {
    let actions: [AutomationBannerAction] = [
      .rotateNow, .notNow, .rotateAnyway, .cancelRotation, .showHandoff, .tryAgain, .showDetails, .startFreshSession,
      .handOffNow, .showPane, .keepDelivering, .turnOnUsage, .dismiss,
    ]
    for source in PaneAutomationSource.allCases {
      for action in actions {
        XCTAssertEqual(
          CorcAskRoute.banner(pane: Ask.api, source: source, action: action).handler,
          .bannerClick(PaneBannerClick.of(action, on: source)), "\(action) on \(source)")
      }
    }
  }

  func testEveryOtherRouteGoesToANamedPlaceOrStaysInTheBubble() {
    let routes: [(CorcAskRoute, CorcAskHandler)] = [
      (.focusPane(Ask.api), .place(.paneFocus)),
      (.openMessages(message: Ask.message), .place(.messages)),
      (.retryMessage(message: Ask.message), .service(.messageRetry)),
      (.resendMessage(message: Ask.message), .service(.messageResend)),
      (.openPlaybook(Ask.securitySweep), .place(.playbook)),
      (.openPlaybooksBanner, .place(.playbooksStatusBanner)),
      (.openNotificationSettings, .place(.notificationSettings)),
      (.showFile(Ask.mainSwift), .place(.fileTab)),
      (.later, .bubbleOnly),
      (.dismiss, .bubbleOnly),
    ]
    for (route, handler) in routes { XCTAssertEqual(route.handler, handler, "\(route)") }
    XCTAssertEqual(Set(routes.compactMap { if case .place(let place) = $1 { place } else { nil } }), Set(CorcAskPlace.allCases))
    XCTAssertEqual(routes.compactMap { if case .service(let service) = $1 { service } else { nil } }, CorcAskService.allCases)
  }

  /// ✗ is the banner's own "no" when it has one: Not Now holds, Do Nothing takes the banner down, Cancel stops.
  func testNoIsTheBannersOwnNoWhenItHasOne() throws {
    let cases: [(String, CorcAskRoute)] = [
      ("rotation.due.context", Ask.onBanner(.notNow)),
      ("rotation.dependents", Ask.onBanner(.notNow)),
      ("rotation.retryHold", Ask.onBanner(.notNow)),
      ("rotation.backgroundProcesses", Ask.onBanner(.cancelRotation)),
      ("limit.shouldContinue", Ask.onBanner(.dismiss, source: .limit)),
      ("nearLimit.fiveHour", Ask.onBanner(.dismiss, source: .limit)),
    ]
    for (name, route) in cases {
      let fixture = try XCTUnwrap(PaneAutomationBannerFixture.all.first { $0.name == name }, name)
      XCTAssertEqual(try XCTUnwrap(Ask.only(Ask.showing(fixture.banner))?.no).route, route, name)
    }
  }
}
