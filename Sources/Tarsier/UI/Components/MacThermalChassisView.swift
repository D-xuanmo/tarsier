import SwiftUI

/// Mac 机身热力分布图（支持笔记本 MacBook 内部透视结构与桌面 Mac 俯视结构）
struct MacThermalChassisView: View {
    @Environment(\.colorScheme) private var colorScheme

    let thermal: ThermalMetrics
    let isLaptop: Bool
    var compact: Bool = false

    @State private var hoveredSensorID: String? = nil

    private func sensor(id: String) -> TemperatureSensorItem? {
        thermal.temperatureSensors.first { $0.id == id }
    }

    private var activeSensor: TemperatureSensorItem? {
        if let hoveredSensorID, let found = sensor(id: hoveredSensorID) {
            return found
        }
        return thermal.temperatureSensors.max(by: { $0.temperatureC < $1.temperatureC })
    }

    private func heatColor(for tempC: Double?) -> Color {
        guard let tempC else { return .secondary }
        if tempC >= 82 { return TarsierPalette.danger }
        if tempC >= 68 { return TarsierPalette.warning }
        if tempC >= 52 { return TarsierPalette.thermal }
        return TarsierPalette.cpu
    }

    private func heatStatusText(for tempC: Double) -> String {
        if tempC >= 82 { return L10n.t("偏高", "Hot") }
        if tempC >= 68 { return L10n.t("温热", "Warm") }
        if tempC >= 48 { return L10n.t("适中", "Normal") }
        return L10n.t("凉爽", "Cool")
    }

    var body: some View {
        VStack(spacing: compact ? 6 : 10) {
            if isLaptop {
                laptopChassisDiagram
            } else {
                desktopChassisDiagram
            }

            inspectorFooter
        }
    }

    // MARK: - Laptop (MacBook) Internal Thermal Cutaway

    private var laptopChassisDiagram: some View {
        let w: CGFloat = compact ? 344 : 282
        let h: CGFloat = compact ? 206 : 266

        let cpuSensor = sensor(id: "cpu")
        let gpuSensor = sensor(id: "gpu")
        let socSensor = sensor(id: "soc")
        let nandSensor = sensor(id: "nand")
        let batSensor = sensor(id: "battery")
        let encSensor = sensor(id: "enclosure")
        let ambSensor = sensor(id: "ambient")
        let wifiSensor = sensor(id: "wireless")

        let fan0 = thermal.fans.indices.contains(0) ? thermal.fans[0] : nil
        let fan1 = thermal.fans.indices.contains(1) ? thermal.fans[1] : nil

        let airY: CGFloat = compact ? 19 : 24
        let upperY: CGFloat = compact ? 62 : 78
        let fanInsetX: CGFloat = compact ? 44 : 42
        let socW: CGFloat = compact ? 168 : 128
        let socH: CGFloat = compact ? 56 : 74
        let midY: CGFloat = compact ? 110 : 142
        let midW: CGFloat = compact ? 154 : 122
        let midH: CGFloat = compact ? 28 : 36
        let midCenterX: CGFloat = compact ? 91 : 75
        let batY: CGFloat = compact ? 146 : 190
        let batH: CGFloat = compact ? 32 : 42
        let palmY: CGFloat = compact ? 183 : 237
        let palmH: CGFloat = compact ? 30 : 36

        let bodyGrad = LinearGradient(
            colors: colorScheme == .dark
                ? [Color(red: 0.17, green: 0.19, blue: 0.23), Color(red: 0.12, green: 0.13, blue: 0.17)]
                : [Color(red: 0.96, green: 0.97, blue: 0.99), Color(red: 0.90, green: 0.92, blue: 0.96)],
            startPoint: .top,
            endPoint: .bottom
        )
        let borderColor = colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)

        return ZStack(alignment: .topLeading) {
            // 1. 铝合金一体机身底壳 + 实时热力光晕层
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(bodyGrad)
                .overlay {
                    thermalGlowCanvas(
                        points: [
                            (CGPoint(x: w * 0.50, y: upperY), compact ? 74 : 78, cpuSensor?.temperatureC ?? socSensor?.temperatureC),
                            (CGPoint(x: w * 0.56, y: upperY + 4), compact ? 62 : 66, gpuSensor?.temperatureC),
                            (CGPoint(x: midCenterX, y: midY), compact ? 46 : 50, nandSensor?.temperatureC),
                            (CGPoint(x: w - midCenterX, y: midY), compact ? 46 : 50, wifiSensor?.temperatureC),
                            (CGPoint(x: w * 0.50, y: batY), compact ? 68 : 72, batSensor?.temperatureC),
                            (CGPoint(x: w * 0.50, y: palmY), compact ? 58 : 64, encSensor?.temperatureC),
                            (CGPoint(x: w * 0.50, y: airY), compact ? 40 : 46, ambSensor?.temperatureC)
                        ]
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1.1)
                )

            // 2. 顶部转轴出风口栅格 + 均热管连线
            Canvas { ctx, size in
                let ventColor = colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.14)
                let ventRect = CGRect(x: size.width * 0.25, y: 5.5, width: size.width * 0.50, height: 3.5)
                ctx.fill(Path(roundedRect: ventRect, cornerRadius: 2), with: .color(ventColor))

                let pipeColor = colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
                let pipeRect = CGRect(x: fanInsetX, y: upperY - 5, width: size.width - fanInsetX * 2, height: 10)
                ctx.fill(Path(roundedRect: pipeRect, cornerRadius: 5), with: .color(pipeColor))

                let notchRect = CGRect(x: size.width * 0.42, y: size.height - 3.5, width: size.width * 0.16, height: 2.5)
                ctx.fill(Path(roundedRect: notchRect, cornerRadius: 1.25), with: .color(ventColor))
            }
            .allowsHitTesting(false)

            // 3. 顶部进风 / 环境温度标签
            if let amb = ambSensor {
                compactPillBadge(
                    sensor: amb,
                    shortLabel: L10n.t("出风", "Air"),
                    width: 104
                )
                .position(x: w * 0.50, y: airY)
            }

            // 4. 左侧风扇
            if let fan0 {
                fanNodeView(fan: fan0, shortName: "F1")
                    .position(x: fanInsetX, y: upperY)
            } else {
                passiveFinBlock()
                    .position(x: fanInsetX, y: upperY)
            }

            // 5. 右侧风扇
            if let fan1 {
                fanNodeView(fan: fan1, shortName: "F2")
                    .position(x: w - fanInsetX, y: upperY)
            } else {
                passiveFinBlock()
                    .position(x: w - fanInsetX, y: upperY)
            }

            // 6. 中央 Apple Silicon SoC 核心芯片区（CPU / GPU / SoC）
            socCoreBlock(cpu: cpuSensor, gpu: gpuSensor, soc: socSensor)
                .frame(width: socW, height: socH)
                .position(x: w * 0.50, y: upperY)

            // 7. 中段逻辑板：左侧 SSD / NAND + 右侧无线模块
            hardwareZoneCard(
                sensor: nandSensor,
                fallbackTitle: "SSD / NAND",
                shortTitle: "SSD",
                icon: "internaldrive"
            )
            .frame(width: midW, height: midH)
            .position(x: midCenterX, y: midY)

            hardwareZoneCard(
                sensor: wifiSensor,
                fallbackTitle: L10n.t("无线网卡", "Wi-Fi"),
                shortTitle: "Wi-Fi",
                icon: "wifi"
            )
            .frame(width: midW, height: midH)
            .position(x: w - midCenterX, y: midY)

            // 8. 下半区：电池模组（三电芯结构轮廓）
            batteryZoneCard(sensor: batSensor)
                .frame(width: w - 28, height: batH)
                .position(x: w * 0.50, y: batY)

            // 9. 底部：触控板与机身掌托区
            palmRestZoneCard(sensor: encSensor)
                .frame(width: w - 28, height: palmH)
                .position(x: w * 0.50, y: palmY)
        }
        .frame(width: w, height: h)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Desktop Mac (Mac Studio / Mac mini / iMac) Thermal Diagram

    private var desktopChassisDiagram: some View {
        let w: CGFloat = compact ? 304 : 264
        let h: CGFloat = compact ? 196 : 250

        let cpuSensor = sensor(id: "cpu")
        let gpuSensor = sensor(id: "gpu")
        let socSensor = sensor(id: "soc")
        let nandSensor = sensor(id: "nand")
        let encSensor = sensor(id: "enclosure")
        let ambSensor = sensor(id: "ambient")
        let wifiSensor = sensor(id: "wireless")
        let fan0 = thermal.fans.first

        let airY: CGFloat = compact ? 18 : 24
        let socY: CGFloat = compact ? 68 : 90
        let midY: CGFloat = compact ? 128 : 162
        let midW: CGFloat = compact ? 132 : 112
        let midH: CGFloat = compact ? 30 : 38
        let botY: CGFloat = compact ? 168 : 214

        let bodyGrad = LinearGradient(
            colors: colorScheme == .dark
                ? [Color(red: 0.17, green: 0.19, blue: 0.23), Color(red: 0.12, green: 0.13, blue: 0.17)]
                : [Color(red: 0.96, green: 0.97, blue: 0.99), Color(red: 0.90, green: 0.92, blue: 0.96)],
            startPoint: .top,
            endPoint: .bottom
        )
        let borderColor = colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)

        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(bodyGrad)
                .overlay {
                    thermalGlowCanvas(
                        points: [
                            (CGPoint(x: w * 0.50, y: socY), 78, cpuSensor?.temperatureC ?? socSensor?.temperatureC),
                            (CGPoint(x: w * 0.58, y: socY + 6), 64, gpuSensor?.temperatureC),
                            (CGPoint(x: w * 0.28, y: midY), 48, nandSensor?.temperatureC),
                            (CGPoint(x: w * 0.72, y: midY), 48, wifiSensor?.temperatureC),
                            (CGPoint(x: w * 0.50, y: botY), 58, encSensor?.temperatureC ?? ambSensor?.temperatureC)
                        ]
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1.1)
                )

            if let amb = ambSensor {
                compactPillBadge(sensor: amb, shortLabel: L10n.t("风道", "Air"), width: 102)
                    .position(x: w * 0.50, y: airY)
            }

            socCoreBlock(cpu: cpuSensor, gpu: gpuSensor, soc: socSensor)
                .frame(width: compact ? 166 : 146, height: compact ? 58 : 76)
                .position(x: fan0 != nil ? w * 0.39 : w * 0.50, y: socY)

            if let fan0 {
                fanNodeView(fan: fan0, shortName: "F1")
                    .position(x: w - 42, y: socY)
            }

            hardwareZoneCard(sensor: nandSensor, fallbackTitle: "SSD / NAND", shortTitle: "SSD", icon: "internaldrive")
                .frame(width: midW, height: midH)
                .position(x: compact ? 82 : 72, y: midY)

            hardwareZoneCard(sensor: wifiSensor, fallbackTitle: L10n.t("无线网卡", "Wi-Fi"), shortTitle: "Wi-Fi", icon: "wifi")
                .frame(width: midW, height: midH)
                .position(x: w - (compact ? 82 : 72), y: midY)

            palmRestZoneCard(sensor: encSensor ?? ambSensor, isDesktop: true)
                .frame(width: w - 32, height: compact ? 30 : 36)
                .position(x: w * 0.50, y: botY)
        }
        .frame(width: w, height: h)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Sub-Components Inside Chassis

    private func thermalGlowCanvas(points: [(CGPoint, CGFloat, Double?)]) -> some View {
        Canvas { ctx, _ in
            for (center, radius, tempC) in points {
                guard let tempC else { continue }
                let color = heatColor(for: tempC)
                let intensity = min(0.42, max(0.14, (tempC - 22.0) / 140.0))
                let grad = Gradient(colors: [
                    color.opacity(colorScheme == .dark ? intensity * 1.15 : intensity),
                    color.opacity(0.0)
                ])
                let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                ctx.fill(
                    Path(ellipseIn: rect),
                    with: .radialGradient(grad, center: center, startRadius: 2, endRadius: radius)
                )
            }
        }
        .allowsHitTesting(false)
    }

    private func socCoreBlock(cpu: TemperatureSensorItem?, gpu: TemperatureSensorItem?, soc: TemperatureSensorItem?) -> some View {
        let peak = [cpu?.temperatureC, gpu?.temperatureC, soc?.temperatureC].compactMap { $0 }.max()
        let borderTint = heatColor(for: peak)
        let isAnyHovered = hoveredSensorID == "cpu" || hoveredSensorID == "gpu" || hoveredSensorID == "soc"

        return VStack(spacing: compact ? 3 : 4) {
            HStack(spacing: 4) {
                diePill(label: "CPU", sensor: cpu)
                diePill(label: "GPU", sensor: gpu)
            }
            if let soc {
                diePill(label: "SoC", sensor: soc)
            } else {
                Text("Apple Silicon")
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(compact ? 4.5 : 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(colorScheme == .dark ? Color.black.opacity(0.36) : Color.white.opacity(0.84))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(borderTint.opacity(isAnyHovered ? 0.85 : 0.42), lineWidth: isAnyHovered ? 1.4 : 1.0)
        )
        .shadow(color: borderTint.opacity(colorScheme == .dark ? 0.22 : 0.12), radius: 5, y: 1)
    }

    private func diePill(label: String, sensor: TemperatureSensorItem?) -> some View {
        let isHovered = sensor != nil && hoveredSensorID == sensor?.id
        let tint = heatColor(for: sensor?.temperatureC)
        return HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(verbatim: sensor.map { String(format: "%.0f°", $0.temperatureC) } ?? "--")
                .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                .foregroundStyle(sensor != nil ? tint : .secondary)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, compact ? 2 : 3.5)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(tint.opacity(isHovered ? 0.22 : 0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(isHovered ? tint.opacity(0.8) : Color.clear, lineWidth: 0.9)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            guard let id = sensor?.id else { return }
            hoveredSensorID = hovering ? id : (hoveredSensorID == id ? nil : hoveredSensorID)
        }
        .help(sensor.map { "\($0.localizedName)：\(String(format: "%.1f°C", $0.temperatureC))" } ?? "")
    }

    private func fanNodeView(fan: FanSensorMetrics, shortName: String) -> some View {
        let isRunning = fan.currentRPM >= 50
        let tint: Color = fan.isManualMode ? TarsierPalette.warning : (isRunning ? TarsierPalette.thermal : .secondary)
        let rpmInt = Int(round(max(0, fan.currentRPM)))

        return ZStack {
            Circle()
                .fill(colorScheme == .dark ? Color.black.opacity(0.32) : Color.white.opacity(0.72))
            Circle()
                .strokeBorder(tint.opacity(isRunning || fan.isManualMode ? 0.55 : 0.22), lineWidth: 1.1)

            VStack(spacing: 1) {
                Image(systemName: isRunning ? "fanblades.fill" : "fanblades")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(tint.opacity(isRunning ? 0.95 : 0.6))
                Text(verbatim: "\(rpmInt)")
                    .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(isRunning ? .primary : .secondary)
            }
        }
        .frame(width: compact ? 44 : 50, height: compact ? 44 : 50)
        .help(L10n.t(
            "\(fan.localizedName)：\(rpmInt) RPM（\(fan.isManualMode ? "手动" : "自动")）",
            "\(fan.localizedName): \(rpmInt) RPM (\(fan.isManualMode ? "Manual" : "Auto"))"
        ))
    }

    private func passiveFinBlock() -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.04))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.09), style: StrokeStyle(lineWidth: 0.75, dash: [3, 2]))
            )
            .frame(width: 44, height: 48)
    }

    private func compactPillBadge(sensor: TemperatureSensorItem, shortLabel: String, width: CGFloat) -> some View {
        let tint = heatColor(for: sensor.temperatureC)
        let isHovered = hoveredSensorID == sensor.id
        return HStack(spacing: 4) {
            Circle().fill(tint).frame(width: 5, height: 5)
            Text(shortLabel)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
            Text(verbatim: String(format: "%.1f°C", sensor.temperatureC))
                .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(
            Capsule()
                .fill(colorScheme == .dark ? Color.black.opacity(0.45) : Color.white.opacity(0.88))
        )
        .overlay(
            Capsule().strokeBorder(tint.opacity(isHovered ? 0.85 : 0.35), lineWidth: isHovered ? 1.1 : 0.75)
        )
        .contentShape(Capsule())
        .onHover { hovering in
            hoveredSensorID = hovering ? sensor.id : (hoveredSensorID == sensor.id ? nil : hoveredSensorID)
        }
        .help("\(sensor.localizedName)：\(String(format: "%.1f°C", sensor.temperatureC))")
    }

    private func hardwareZoneCard(
        sensor: TemperatureSensorItem?,
        fallbackTitle: String,
        shortTitle: String,
        icon: String
    ) -> some View {
        let isHovered = sensor != nil && hoveredSensorID == sensor?.id
        let tint = heatColor(for: sensor?.temperatureC)

        return HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(sensor != nil ? tint : .secondary)
            Text(shortTitle)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(sensor != nil ? .primary : .secondary)
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(verbatim: sensor.map { String(format: "%.1f°C", $0.temperatureC) } ?? "--")
                .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                .foregroundStyle(sensor != nil ? tint : .secondary)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(colorScheme == .dark ? Color.black.opacity(0.28) : Color.white.opacity(0.76))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isHovered ? tint.opacity(0.85) : (sensor != nil ? tint.opacity(0.26) : Color.primary.opacity(0.08)),
                    lineWidth: isHovered ? 1.2 : 0.8
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            guard let id = sensor?.id else { return }
            hoveredSensorID = hovering ? id : (hoveredSensorID == id ? nil : hoveredSensorID)
        }
        .help(sensor.map { "\($0.localizedName)：\(String(format: "%.1f°C", $0.temperatureC))" } ?? fallbackTitle)
    }

    private func batteryZoneCard(sensor: TemperatureSensorItem?) -> some View {
        let isHovered = sensor != nil && hoveredSensorID == sensor?.id
        let tint = heatColor(for: sensor?.temperatureC)

        return ZStack {
            // 三段电芯内部轮廓线
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(colorScheme == .dark ? Color.black.opacity(0.26) : Color.white.opacity(0.70))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(
                                    isHovered ? tint.opacity(0.75) : (sensor != nil ? tint.opacity(0.22) : Color.primary.opacity(0.08)),
                                    lineWidth: isHovered ? 1.1 : 0.75
                                )
                        )
                }
            }

            HStack(spacing: 5) {
                Image(systemName: TarsierSymbols.batteryLevel)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(sensor != nil ? tint : .secondary)
                Text(L10n.t("电池模组", "Battery Pack"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(verbatim: sensor.map { String(format: "%.1f°C", $0.temperatureC) } ?? "--")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(sensor != nil ? tint : .secondary)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(colorScheme == .dark ? Color.black.opacity(0.48) : Color.white.opacity(0.90))
            )
            .overlay(
                Capsule().strokeBorder(tint.opacity(isHovered ? 0.8 : 0.25), lineWidth: 0.75)
            )
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            guard let id = sensor?.id else { return }
            hoveredSensorID = hovering ? id : (hoveredSensorID == id ? nil : hoveredSensorID)
        }
        .help(sensor.map { "\($0.localizedName)：\(String(format: "%.1f°C", $0.temperatureC))" } ?? L10n.t("电池模组", "Battery Pack"))
    }

    private func palmRestZoneCard(sensor: TemperatureSensorItem?, isDesktop: Bool = false) -> some View {
        let isHovered = sensor != nil && hoveredSensorID == sensor?.id
        let tint = heatColor(for: sensor?.temperatureC)
        let title = isDesktop ? L10n.t("机身外壳", "Enclosure") : L10n.t("机身 / 掌托", "Palm Rest")

        return ZStack {
            // 笔记本触控板虚线轮廓
            if !isDesktop {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.12), lineWidth: 0.85)
                    .frame(width: 96, height: 28)
            }

            HStack(spacing: 5) {
                Image(systemName: isDesktop ? "macstudio" : "hand.point.up.left")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(sensor != nil ? tint : .secondary)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(verbatim: sensor.map { String(format: "%.1f°C", $0.temperatureC) } ?? "--")
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(sensor != nil ? tint : .secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(colorScheme == .dark ? Color.black.opacity(0.42) : Color.white.opacity(0.86))
            )
            .overlay(
                Capsule().strokeBorder(isHovered ? tint.opacity(0.85) : tint.opacity(0.24), lineWidth: isHovered ? 1.1 : 0.75)
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            guard let id = sensor?.id else { return }
            hoveredSensorID = hovering ? id : (hoveredSensorID == id ? nil : hoveredSensorID)
        }
        .help(sensor.map { "\($0.localizedName)：\(String(format: "%.1f°C", $0.temperatureC))" } ?? title)
    }

    // MARK: - Bottom Inspector & Heat Scale Legend

    private var inspectorFooter: some View {
        VStack(spacing: 7) {
            if let active = activeSensor {
                let tint = heatColor(for: active.temperatureC)
                HStack(spacing: 6) {
                    Circle()
                        .fill(tint)
                        .frame(width: 6.5, height: 6.5)
                    Text(hoveredSensorID != nil ? active.localizedName : L10n.t("最高 · \(active.localizedName)", "Peak · \(active.localizedName)"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(heatStatusText(for: active.temperatureC))
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(tint)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(tint.opacity(0.12), in: Capsule())
                    Spacer(minLength: 4)
                    Text(verbatim: String(format: "%.1f°C", active.temperatureC))
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(tint)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(TarsierPalette.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            // 温度色阶图例（紧凑模式下省略独立图例行以保持零滚动）
            if !compact {
                HStack(spacing: 6) {
                    Text("30°")
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.tertiary)
                    LinearGradient(
                        colors: [TarsierPalette.cpu, TarsierPalette.thermal, TarsierPalette.warning, TarsierPalette.danger],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(height: 4)
                    .clipShape(Capsule())
                    Text("90°C")
                        .font(.system(size: 9).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 2)
            }
        }
    }
}
