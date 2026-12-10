import Foundation
import Testing

@testable import BiteLog

/// サーバーとやり取りする体組成の JSON に、除脂肪量が載る。
struct BodyLeanMassCodingTests {

  @Test func 除脂肪量を送る() throws {
    let dto = BodyMeasurementCreateDTO(
      sourceDate: "2026-01-02", measuredAt: "2026-01-01T22:30:00.000Z", measurementIndex: 0,
      itemCount: 1, inputMethod: "InBody からヘルスケア経由", leanBodyMassKg: 47.4)

    let object = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(dto)) as? [String: Any])

    #expect(object["leanBodyMassKg"] as? Double == 47.4)
    #expect(object["muscleMassKg"] == nil)
  }

  @Test func 一覧の測定から除脂肪量を読む() throws {
    let json = Data(
      """
      {"id": "a", "sourceDate": "2026-01-02", "measuredAt": "2026-01-01T22:30:00.000Z",
       "weightKg": 60.4, "bodyFatPercent": 21.5, "muscleMassKg": null, "leanBodyMassKg": 47.4}
      """.utf8)

    let dto = try JSONDecoder().decode(BodyMeasurementDTO.self, from: json)

    #expect(dto.leanBodyMassKg == 47.4)
    #expect(BodyMetric.leanBodyMassKg.value(of: dto) == 47.4)
    #expect(BodyMetric.muscleMassKg.value(of: dto) == nil)
  }

  @Test func 日次の統計から除脂肪量を読む() throws {
    let json = Data(
      """
      {"date": "2026-01-02", "calories": 0, "protein": 0, "fat": 0, "netCarbs": 0,
       "dietaryFiber": 0, "weightKg": 60.4, "leanBodyMassKg": 47.4}
      """.utf8)

    let stat = try JSONDecoder().decode(DailyStatDTO.self, from: json)

    #expect(stat.leanBodyMassKg == 47.4)
  }
}
