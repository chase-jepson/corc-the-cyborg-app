#!/usr/bin/env swift
// Renders Corc's three sound effects (step 6 plan §4.10) as 16-bit PCM, mono, 44.1 kHz WAV files.
// Pure Swift, no third-party tools. The output is deterministic: the same script gives byte-identical files
// (no randomness, no clock; the only maths is sin/exp on fixed inputs, rounded to whole samples).
//
// usage: swift Scripts/make-corc-sounds.swift [<output folder>]
// default folder: Packages/CorcAvatarCore/Sources/CorcAvatarHost/Sounds/Audio (run from the repo root)
import Foundation

let sampleRate = 44_100

/// One tone: a sine that glides from `startHz` to `endHz`, plus a quieter octave partial, under a short
/// raised-cosine fade in and fade out. Peak stays well under full scale (no clipping).
struct Tone {
  let file: String
  let seconds: Double
  let startHz: Double
  let endHz: Double
  let partialLevel: Double
  let fadeIn: Double
  let fadeOut: Double
  let peak: Double
}

let tones = [
  // A new ask: a quick rising chirp, bright and short.
  Tone(file: "corc-ask.wav", seconds: 0.26, startHz: 880, endHz: 1320, partialLevel: 0.2, fadeIn: 0.012, fadeOut: 0.09, peak: 0.30),
  // An answer is ready: one soft high blip with a gentle decay.
  Tone(file: "corc-answer.wav", seconds: 0.20, startHz: 1046.5, endHz: 1046.5, partialLevel: 0.15, fadeIn: 0.010, fadeOut: 0.14, peak: 0.28),
  // A failed call: a low tone that sags a little in pitch.
  Tone(file: "corc-failed.wav", seconds: 0.45, startHz: 196, endHz: 158, partialLevel: 0.3, fadeIn: 0.020, fadeOut: 0.16, peak: 0.32),
]

func samples(for tone: Tone) -> [Int16] {
  let count = Int((tone.seconds * Double(sampleRate)).rounded())
  var phase = 0.0
  return (0..<count).map { index in
    let t = Double(index) / Double(sampleRate)
    let progress = t / tone.seconds
    let hz = tone.startHz + (tone.endHz - tone.startHz) * progress
    phase += 2 * Double.pi * hz / Double(sampleRate)
    let wave = (sin(phase) + tone.partialLevel * sin(2 * phase)) / (1 + tone.partialLevel)
    let rise = t < tone.fadeIn ? 0.5 - 0.5 * cos(Double.pi * t / tone.fadeIn) : 1
    let left = tone.seconds - t
    let fall = left < tone.fadeOut ? 0.5 - 0.5 * cos(Double.pi * left / tone.fadeOut) : 1
    return Int16((wave * rise * fall * tone.peak * 32767).rounded())
  }
}

func wav(from pcm: [Int16]) -> Data {
  func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * UInt32($0))) & 0xFF) } }
  func le16(_ v: UInt16) -> [UInt8] { (0..<2).map { UInt8((v >> (8 * UInt16($0))) & 0xFF) } }
  let dataBytes = UInt32(pcm.count * 2)
  var out = [UInt8]()
  out += Array("RIFF".utf8) + le32(36 + dataBytes) + Array("WAVE".utf8)
  out += Array("fmt ".utf8) + le32(16) + le16(1) + le16(1) + le32(UInt32(sampleRate)) + le32(UInt32(sampleRate * 2)) + le16(2) + le16(16)
  out += Array("data".utf8) + le32(dataBytes)
  for sample in pcm { out += le16(UInt16(bitPattern: sample)) }
  return Data(out)
}

let folder = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Packages/CorcAvatarCore/Sources/CorcAvatarHost/Sounds/Audio")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for tone in tones {
  try wav(from: samples(for: tone)).write(to: folder.appendingPathComponent(tone.file))
}
