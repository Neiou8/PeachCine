class SeekGesture {
  const SeekGesture(this.startMs, this.startX, this.durationMs);

  final int startMs, durationMs;
  final double startX;

  int? target(double currentX) {
    final distance = currentX - startX;
    if (distance.abs() < 12) return null;
    final target = (startMs + distance * 250).round().clamp(0, durationMs);
    return target == startMs ? null : target;
  }
}
