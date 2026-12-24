/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import AVFoundation
import Combine
import SwiftUI
import Defaults

class WebcamManager: NSObject, ObservableObject {
    static let shared = WebcamManager()
    
    @Published var previewLayer: AVCaptureVideoPreviewLayer? {
        didSet {
            objectWillChange.send()
        }
    }
    
    private var captureSession: AVCaptureSession?
    private var captureSessionGeneration: UInt64?
    @Published var isSessionRunning: Bool = false {
        didSet {
            objectWillChange.send()
        }
    }
    
    @Published var authorizationStatus: AVAuthorizationStatus = .notDetermined {
        didSet {
            objectWillChange.send()
        }
    }
    
    @Published var cameraAvailable: Bool = false {
        didSet {
            objectWillChange.send()
        }
    }

    @Published var availableCameras: [AVCaptureDevice] = [] {
        didSet {
            objectWillChange.send()
        }
    }

    private let sessionQueue = DispatchQueue(label: "DynamicIsland.WebcamManager.SessionQueue", qos: .userInitiated)
    private let stateLock = NSLock()
    private var lifecycle = WebcamSessionLifecycle()
    private var hasAvailableCamera: Bool = false
    private var cancellables: Set<AnyCancellable> = []

    var hasVisiblePreview: Bool {
        stateLock.withLock { lifecycle.hasVisiblePreview }
    }
    
    // MARK: - Constants
    
    enum WebcamError: Error, LocalizedError {
        case deviceUnavailable
        case accessDenied
        case configurationFailed(String)
        
        var errorDescription: String? {
            switch self {
            case .deviceUnavailable:
                return String(localized: "No camera devices available")
            case .accessDenied:
                return String(localized: "Camera access denied")
            case .configurationFailed(let message):
                return String(localized: "Camera configuration failed: \(message)")
            }
        }
    }
    
    // MARK: - Properties
    
    private override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(deviceWasDisconnected), name: .AVCaptureDeviceWasDisconnected, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(deviceWasConnected), name: .AVCaptureDeviceWasConnected, object: nil)
        setupPreferenceObservers()
        checkCameraAvailability()
    }
    
    deinit {
        cancellables.forEach { $0.cancel() }
        cancellables.removeAll()
        NotificationCenter.default.removeObserver(self)
        
        if let session = captureSession {
            if session.isRunning {
                session.stopRunning()
            }
        }
        captureSession = nil
        captureSessionGeneration = nil
            
        previewLayer = nil
    }

    private func setupPreferenceObservers() {
        Defaults.publisher(.showMirror, options: [])
            .map(\.newValue)
            .removeDuplicates()
            .sink { [weak self] isEnabled in
                guard let self else { return }
                let (shouldTeardown, stopGeneration) = self.stateLock.withLock { () -> (Bool, UInt64) in
                    let action = self.lifecycle.handleMirrorEnabledChange(isEnabled)
                    return (!isEnabled || action == .stop, self.lifecycle.generation)
                }
                if shouldTeardown {
                    self.performStopTeardown(for: stopGeneration)
                }
            }
            .store(in: &cancellables)

        Defaults.publisher(.enableMinimalisticUI, options: [])
            .map(\.newValue)
            .removeDuplicates()
            .sink { [weak self] isMinimalistic in
                guard let self else { return }
                let (shouldTeardown, stopGeneration) = self.stateLock.withLock { () -> (Bool, UInt64) in
                    let action = self.lifecycle.handleMinimalisticUIChange(isMinimalistic)
                    return (isMinimalistic || action == .stop, self.lifecycle.generation)
                }
                if shouldTeardown {
                    self.performStopTeardown(for: stopGeneration)
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Preview & Settings Lifecycle

    func setPreviewVisible(_ isVisible: Bool, token: UUID) {
        let (action, generation) = stateLock.withLock {
            (lifecycle.setPreviewVisible(isVisible, token: token), lifecycle.generation)
        }
        execute(action, generation: generation)
    }

    func handleCameraSelectionChange(to selectedCameraID: String) {
        let isMirrorEnabled = Defaults[.showMirror]
        let isMinimalisticUIEnabled = Defaults[.enableMinimalisticUI]
        let (action, generation) = stateLock.withLock {
            (
                lifecycle.handleCameraSelectionChange(
                    selectedCameraID: selectedCameraID,
                    isMirrorEnabled: isMirrorEnabled,
                    isMinimalisticUIEnabled: isMinimalisticUIEnabled,
                    isCameraAvailable: hasAvailableCamera
                ),
                lifecycle.generation
            )
        }
        if WebcamSessionLifecycle.isNoneSelection(selectedCameraID) {
            // Always tear down any residual capture session when reverting to "None".
            performStopTeardown(for: generation)
            return
        }
        execute(action, generation: generation)
    }

    func handleSettingsWindowClosed() {
        let (shouldTeardown, stopGeneration) = stateLock.withLock { () -> (Bool, UInt64) in
            let action = lifecycle.handleSettingsWindowClosed()
            return (action == .stop || !lifecycle.hasVisiblePreview, lifecycle.generation)
        }
        if shouldTeardown {
            performStopTeardown(for: stopGeneration)
        }
    }

    func stopSessionIfPreviewHidden() {
        handleSettingsWindowClosed()
    }

    // MARK: - Camera Management
    
    /// Checks current authorization status and requests access if needed
    func checkAndRequestVideoAuthorization() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        DispatchQueue.main.async {
            self.authorizationStatus = status
        }
        
        switch status {
        case .authorized:
            checkCameraAvailability() // Check availability if authorized
        case .notDetermined:
            requestVideoAccess()
        case .denied, .restricted:
            NSLog("Camera access denied or restricted")
        @unknown default:
            NSLog("Unknown authorization status")
        }
    }
    
    /// Requests access to the camera
    private func requestVideoAccess() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                self?.authorizationStatus = granted ? .authorized : .denied
                if granted {
                    self?.checkCameraAvailability() // Check availability if access granted
                }
            }
        }
    }
    
    /// Checks if any camera devices are available
    func checkCameraAvailability() {
        let availableDevices = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera, .deskViewCamera, .externalUnknown],
            mediaType: .video,
            position: .unspecified
        ).devices
        
        let hasAvailableDevices = !availableDevices.isEmpty
        stateLock.withLock {
            hasAvailableCamera = hasAvailableDevices
        }
        
        DispatchQueue.main.async {
            self.availableCameras = availableDevices
            self.cameraAvailable = hasAvailableDevices
        }
    }

    private func isGenerationCurrent(_ generation: UInt64) -> Bool {
        stateLock.withLock {
            lifecycle.isCurrentGeneration(generation)
        }
    }

    private func isSessionActiveNow() -> Bool {
        stateLock.withLock {
            lifecycle.isSessionActive
        }
    }

    private func execute(_ action: WebcamSessionAction, generation: UInt64) {
        switch action {
        case .none:
            break
        case .start(let startGeneration), .restart(let startGeneration):
            configureAndStartSession(for: startGeneration)
        case .stop:
            performStopTeardown(for: generation)
        }
    }
    
    /// Configures and starts the capture session on `sessionQueue`, aborting immediately
    /// if a newer stop or restart invalidated `generation`.
    private func configureAndStartSession(for generation: UInt64) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            guard self.isGenerationCurrent(generation) else { return }
            
            // Clean up any existing session before creating a new one
            self.cleanupExistingSession()
            guard self.isGenerationCurrent(generation) else { return }
            
            let session = AVCaptureSession()
            
            do {
                let discoverySession = AVCaptureDevice.DiscoverySession(
                    deviceTypes: [.external, .builtInWideAngleCamera, .deskViewCamera, .externalUnknown],
                    mediaType: .video,
                    position: .unspecified
                )
                
                let devices = discoverySession.devices
                let selectedID = Defaults[.selectedCameraID]
                let resolvedID = WebcamSessionLifecycle.resolveCameraID(
                    selectedCameraID: selectedID,
                    availableCameraIDs: devices.map(\.uniqueID)
                )
                let videoDevice = resolvedID.flatMap { targetID in
                    devices.first(where: { $0.uniqueID == targetID })
                }
                
                guard let videoDevice = videoDevice else {
                    NSLog("No video devices available")
                    self.stateLock.withLock {
                        self.hasAvailableCamera = false
                        self.lifecycle.markSessionDidStop(generation: generation)
                    }
                    DispatchQueue.main.async {
                        self.availableCameras = devices
                        self.cameraAvailable = false
                        if !self.isSessionActiveNow() {
                            self.isSessionRunning = false
                            self.previewLayer = nil
                        }
                    }
                    return
                }
                
                NSLog("Using camera: \(videoDevice.localizedName) (ID: \(videoDevice.uniqueID))")
                
                // Lock device for configuration
                try videoDevice.lockForConfiguration()
                defer { videoDevice.unlockForConfiguration() }
                
                let videoInput = try AVCaptureDeviceInput(device: videoDevice)
                guard session.canAddInput(videoInput) else {
                    throw NSError(domain: "DynamicIsland.WebcamManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Cannot add video input"])
                }
                
                session.beginConfiguration()
                session.sessionPreset = .high
                session.addInput(videoInput)
                
                let videoOutput = AVCaptureVideoDataOutput()
                videoOutput.setSampleBufferDelegate(nil, queue: nil)
                if session.canAddOutput(videoOutput) {
                    session.addOutput(videoOutput)
                }
                session.commitConfiguration()
                
                guard self.isGenerationCurrent(generation) else {
                    self.teardownSession(session)
                    return
                }
                
                self.captureSession = session
                self.captureSessionGeneration = generation
                session.startRunning()
                
                guard self.isGenerationCurrent(generation) else {
                    self.cleanupExistingSession(upToGeneration: generation)
                    return
                }
                
                let running = session.isRunning
                guard running else {
                    NSLog("Capture session failed to enter running state")
                    if self.captureSession === session {
                        self.captureSession = nil
                        self.captureSessionGeneration = nil
                    }
                    self.teardownSession(session)
                    self.stateLock.withLock {
                        self.lifecycle.markSessionDidStop(generation: generation)
                    }
                    DispatchQueue.main.async {
                        self.availableCameras = devices
                        self.cameraAvailable = !devices.isEmpty
                        if !self.isSessionActiveNow() {
                            self.isSessionRunning = false
                            self.previewLayer = nil
                        }
                    }
                    return
                }

                let activeDeviceID = videoDevice.uniqueID
                self.stateLock.withLock {
                    self.lifecycle.markSessionDidStart(generation: generation, cameraID: activeDeviceID)
                }
                
                DispatchQueue.main.async {
                    self.availableCameras = devices
                    self.cameraAvailable = true
                    guard self.isGenerationCurrent(generation) else {
                        return
                    }
                    if WebcamSessionLifecycle.isNoneSelection(Defaults[.selectedCameraID]) {
                        Defaults[.selectedCameraID] = activeDeviceID
                    }
                    let previewLayer = AVCaptureVideoPreviewLayer(session: session)
                    previewLayer.videoGravity = .resizeAspectFill
                    self.previewLayer = previewLayer
                    self.isSessionRunning = true
                }
                
                NSLog("Capture session started successfully")
            } catch {
                NSLog("Failed to setup capture session: \(error.localizedDescription)")
                self.teardownSession(session)
                self.stateLock.withLock {
                    self.lifecycle.markSessionDidStop(generation: generation)
                }
                DispatchQueue.main.async {
                    if !self.isSessionActiveNow() {
                        self.isSessionRunning = false
                        self.previewLayer = nil
                    }
                }
            }
        }
    }

    private func teardownSession(_ session: AVCaptureSession) {
        if session.isRunning {
            session.stopRunning()
        }
        session.beginConfiguration()
        for input in session.inputs {
            session.removeInput(input)
        }
        for output in session.outputs {
            session.removeOutput(output)
        }
        session.commitConfiguration()
    }
    
    /// Cleans up an existing capture session, removing all inputs and outputs.
    /// When `stopGeneration` is provided, sessions started by a newer generation are preserved.
    @discardableResult
    private func cleanupExistingSession(upToGeneration stopGeneration: UInt64? = nil) -> Bool {
        if let stopGeneration,
           !WebcamSessionLifecycle.shouldTearDownSession(
               sessionGeneration: self.captureSessionGeneration,
               stopGeneration: stopGeneration
           ) {
            return false
        }

        guard let existingSession = self.captureSession else {
            return false
        }

        teardownSession(existingSession)
        self.captureSession = nil
        self.captureSessionGeneration = nil
        
        DispatchQueue.main.async {
            if !self.isSessionActiveNow() {
                if self.previewLayer != nil {
                    self.previewLayer = nil
                }
                if self.isSessionRunning {
                    self.isSessionRunning = false
                }
            }
        }
        return true
    }

    private func performStopTeardown(for stopGeneration: UInt64) {
        let resetUI = { [weak self] in
            guard let self else { return }
            if !self.isSessionActiveNow() {
                if self.isSessionRunning {
                    self.isSessionRunning = false
                }
                if self.previewLayer != nil {
                    self.previewLayer = nil
                }
            }
        }
        if Thread.isMainThread {
            resetUI()
        } else {
            DispatchQueue.main.async(execute: resetUI)
        }

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.cleanupExistingSession(upToGeneration: stopGeneration) {
                NSLog("Capture session stopped and cleaned up")
            }
        }
    }

    @objc private func deviceWasDisconnected(notification: Notification) {
        NSLog("Camera device was disconnected")
        stopSession()
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.checkCameraAvailability()
        }
    }

    @objc private func deviceWasConnected(notification: Notification) {
        NSLog("Camera device was connected")
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.checkCameraAvailability()
        }
    }
    
    func startSession() {
        let isMirrorEnabled = Defaults[.showMirror]
        let isMinimalisticUIEnabled = Defaults[.enableMinimalisticUI]
        let (action, generation) = stateLock.withLock {
            (
                lifecycle.requestStart(
                    isMirrorEnabled: isMirrorEnabled,
                    isMinimalisticUIEnabled: isMinimalisticUIEnabled,
                    isCameraAvailable: hasAvailableCamera
                ),
                lifecycle.generation
            )
        }
        execute(action, generation: generation)
    }
    
    func stopSession() {
        let stopGeneration = stateLock.withLock { () -> UInt64 in
            _ = lifecycle.requestStop()
            return lifecycle.generation
        }
        performStopTeardown(for: stopGeneration)
    }
}
