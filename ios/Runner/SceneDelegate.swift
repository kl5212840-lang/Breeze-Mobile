import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    guard let flutter = window?.rootViewController as? BreezeFlutterViewController else { return }
    flutter.registerVideoOrientationChannel()
    guard !flutter.isDisplayingFlutterUI else { return }
    flutter.splashScreenView = UIStoryboard(name: "LaunchScreen", bundle: nil)
      .instantiateInitialViewController()?.view
  }
}

final class BreezeFlutterViewController: FlutterViewController {
  private var rotation: UUID?
  private var orientationWait: (id: UUID, landscape: Bool, result: FlutterResult)?
  private var heldPlayerFrame: (cover: UIView, picture: UIView, inlinePicture: CGRect?)?

  func registerVideoOrientationChannel() {
    FlutterMethodChannel(name: "breeze.video.orientation", binaryMessenger: binaryMessenger)
      .setMethodCallHandler { [weak self] call, result in
        guard let self else { result(nil); return }
        switch call.method {
        case "holdPlayerFrame":
          guard let args = call.arguments as? [String: Any],
                let picture = self.frameRect(args["picture"]) else {
            result(false)
            return
          }
          result(self.holdPlayerFrame(picture, inlinePicture: self.frameRect(args["inlinePicture"])))
        case "releasePlayerFrame":
          self.releasePlayerFrame(animated: call.arguments as? Bool == true)
          result(nil)
        case "waitForOrientation":
          guard let landscape = call.arguments as? Bool else { result(false); return }
          self.waitForOrientation(landscape: landscape, result: result)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
  }

  override func viewWillTransition(
    to size: CGSize,
    with coordinator: UIViewControllerTransitionCoordinator
  ) {
    super.viewWillTransition(to: size, with: coordinator)
    guard coordinator.transitionDuration > 0 else { return }
    let id = UUID()
    rotation = id
    // Flutter can report the new viewport while UIKit still transforms it.
    let registered = coordinator.animate(alongsideTransition: { [weak self] _ in
      self?.fitHeldPlayerFrame(to: size)
    }) { [weak self] _ in
      self?.finishRotation(id)
    }
    if !registered {
      DispatchQueue.main.asyncAfter(deadline: .now() + coordinator.transitionDuration) { [weak self] in
        self?.finishRotation(id)
      }
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    completeOrientationIfReady()
  }

  private func frameRect(_ argument: Any?) -> CGRect? {
    guard let values = argument as? [Double], values.count == 4,
          values.allSatisfy({ $0.isFinite }), values[2] > 0, values[3] > 0 else {
      return nil
    }
    return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
  }

  private func holdPlayerFrame(_ bounds: CGRect, inlinePicture: CGRect?) -> Bool {
    releasePlayerFrame(animated: false)
    guard !UIAccessibility.isReduceMotionEnabled, let view = viewIfLoaded,
          view.window != nil else { return false }
    let region = bounds.intersection(view.bounds)
    guard !region.isEmpty,
          let picture = view.resizableSnapshotView(
            from: region, afterScreenUpdates: true, withCapInsets: .zero
          ) else { return false }
    let cover = UIView(frame: view.bounds)
    cover.backgroundColor = .black
    cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    cover.clipsToBounds = true
    cover.isUserInteractionEnabled = false
    cover.accessibilityElementsHidden = true
    picture.frame = region
    cover.addSubview(picture)
    view.addSubview(cover)
    heldPlayerFrame = (cover, picture, inlinePicture)
    return true
  }

  private func fitHeldPlayerFrame(to size: CGSize) {
    guard let frame = heldPlayerFrame else { return }
    let picture = frame.picture
    let original = picture.frame.size
    guard original.width > 0, original.height > 0 else { return }
    let viewport = CGRect(origin: .zero, size: size)
    let inline = size.height > size.width ? frame.inlinePicture?.intersection(viewport) : nil
    let destination = inline.flatMap { $0.isEmpty ? nil : $0 } ?? viewport
    let scale = min(destination.width / original.width, destination.height / original.height)
    let width = original.width * scale
    let height = original.height * scale
    picture.frame = CGRect(x: destination.midX - width / 2, y: destination.midY - height / 2,
                           width: width, height: height)
  }

  private func releasePlayerFrame(animated: Bool) {
    guard let cover = heldPlayerFrame?.cover else { return }
    heldPlayerFrame = nil
    if animated && !UIAccessibility.isReduceMotionEnabled {
      UIView.animate(withDuration: 0.1) { cover.alpha = 0 } completion: { _ in
        cover.removeFromSuperview()
      }
    } else {
      cover.removeFromSuperview()
    }
  }

  private func finishRotation(_ id: UUID) {
    guard rotation == id else { return }
    rotation = nil
    DispatchQueue.main.async { [weak self] in self?.completeOrientationIfReady() }
  }

  private func waitForOrientation(landscape: Bool, result: @escaping FlutterResult) {
    orientationWait?.result(false)
    let id = UUID()
    orientationWait = (id, landscape, result)
    DispatchQueue.main.async { [weak self] in self?.completeOrientationIfReady() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
      guard let self, let wait = self.orientationWait, wait.id == id else { return }
      self.orientationWait = nil
      wait.result(false)
    }
  }

  private func completeOrientationIfReady() {
    guard let wait = orientationWait, rotation == nil,
          let view = viewIfLoaded, let scene = view.window?.windowScene else { return }
    let orientation: UIInterfaceOrientation
    if #available(iOS 26.0, *) {
      orientation = scene.effectiveGeometry.interfaceOrientation
    } else {
      orientation = scene.interfaceOrientation
    }
    let bounds = view.bounds
    guard wait.landscape
        ? orientation.isLandscape && bounds.width > bounds.height
        : orientation.isPortrait && bounds.height > bounds.width else { return }
    orientationWait = nil
    wait.result(true)
  }
}
