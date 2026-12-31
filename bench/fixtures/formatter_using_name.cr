# `using` is a name in a Crystal file: only a `.iyi` file has the word, and refuses it.
def twice(using : Int32)
  using * 2
end

def counted
  using = 1
  using
end

puts twice(using: 2) + counted
efficient alternative to using a `Channel(Nil)`
