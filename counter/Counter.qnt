module Counter {
  var count: int
  action init = count' = 0
  action step = count' = if (count < 2) count + 1 else count
  val bounded = count <= 2
  val belowTwo = count < 2
}
