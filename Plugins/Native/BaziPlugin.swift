import Foundation

struct BaziPlugin: OraclePlugin {
    var descriptor: OraclePluginDescriptor {
        var value = NativeCalendar.descriptor(.bazi,
            summary: L10n.text("根据出生资料排八字，计算十神、五行、藏干、纳音与大运。", "Calculates the Four Pillars, Ten Gods, elements, hidden stems, Na Yin and luck cycles from the birth details."),
            required: [.birthDate, .birthTimeZone, .birthCoordinates], optional: [.birthTime, .gender],
            questions: [L10n.text("个人阶段", "Personal phases"), L10n.text("长期事业", "Long-term career"), L10n.text("关系", "Relationships"), L10n.text("自我梳理", "Self-reflection")],
            output: L10n.text("四柱、十神、五行表层计数、藏干、纳音、旬空。排盘性别确定时计算八步大运，时辰未知时给出起运及交运范围。", "Four Pillars, Ten Gods, unweighted elements, hidden stems, Na Yin and void branches. Eight luck cycles when chart gender is known, with start and transition ranges when birth time is unknown."),
            limitations: [L10n.text("立春与十二节以实际交节时刻为界。出生时刻已知时，日柱和时柱按真太阳时计算，采用 sect 2 零点换日。出生年份为 1900–2100。", "Year and month boundaries use actual solar-term instants. When birth time is known, day and hour pillars use apparent solar time with sect 2 midnight day changes. Supported birth years are 1900–2100."),
                          L10n.text("排盘需要已确认的出生地经纬度。时辰未知时，日柱按所填出生日期计算。每个未确定的干支字用一个下划线占位，时柱显示两个下划线。", "Confirmed birth coordinates are required. With an unknown birth time, the day pillar uses the entered birth date. Each undetermined stem or branch uses one underscore, so the hour pillar displays two."),
                          L10n.text("尚未实现神煞、格局和喜用神完整判断；不预测疾病、寿命或必然事件。", "Full Shen Sha, chart pattern and favorable-element analysis are unavailable. The chart does not predict illness, lifespan or inevitable events.")])
        value.version = TrueSolarBaziEngine.resultVersion
        return value
    }

    func calculate(_ input: OracleInput) async throws -> OracleResult {
        await TrueSolarBaziEngine.shared.calculate(profile: input.profile, asOf: input.castingDate).result
    }
}
