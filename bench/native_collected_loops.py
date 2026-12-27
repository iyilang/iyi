#!/usr/bin/env python3
"""Ordinary programs whose functions are all that holds their buffers, beside a thread that collects without a pause.

    native_collected_loops.py SEED > program.iyi

Each of the eight functions makes one to three arrays, strings or raw buffers, reads and writes them in loops up to three deep, at
indices made of the loops' counters, and answers a number. Nothing outside the function names the buffers. The program run with an
argument leaves the collecting thread out: both runs print the same, unless an object was freed under its reader, whose memory the
collecting thread is given next and writes over. bench/native_stack_root_exercise.sh runs them.
"""
import random
import sys

r=random.Random(int(sys.argv[1])); n=0
def fresh(p):
    global n; n+=1; return f"{p}{n}"
KINDS=['ai64','ai32','au8','astr','aobj','ast','pi64','str']
def make(kind,name,size):
    if kind=='ai64': return [f"{name} = [] of Int64",f"{size}.times {{ |i| {name} << (i.to_i64 &* 7 &+ s) }}"]
    if kind=='ai32': return [f"{name} = [] of Int32",f"{size}.times {{ |i| {name} << i &* 5 &+ 3 }}"]
    if kind=='au8': return [f"{name} = [] of UInt8",f"{size}.times {{ |i| {name} << (i & 127).to_u8 }}"]
    if kind=='astr': return [f"{name} = [] of String",f"{size}.times {{ |i| {name} << \"v#{{i &* 3}}\" }}"]
    if kind=='aobj': return [f"{name} = [] of Node",f"{size}.times {{ |i| {name} << Node.new(i.to_i64 &+ s) }}"]
    if kind=='ast': return [f"{name} = [] of Rec",f"{size}.times {{ |i| {name} << Rec.new(i.to_i64, Node.new(i.to_i64 &* 3), i.to_f64) }}"]
    if kind=='pi64': return [f"{name} = Pointer(Int64).malloc({size}_u64)",f"{size}.times {{ |i| {name}[i] = i.to_i64 &* 9 &+ s }}"]
    if kind=='str': return [f"{name} = built({size})"]
def read(kind,e):
    return {'ai64':e,'ai32':f"{e}.to_i64",'au8':f"{e}.to_i64",'astr':f"{e}.bytesize.to_i64",'aobj':f"{e}.value",'ast':f"({e}.a &+ {e}.node.value)",'pi64':e}[kind]
def index(size,vars_):
    """an expression in 0...size, from the counters in reach (name, limit)"""
    v,l=r.choice(vars_); w=r.random()
    if w<.2: return f"({v} % {size})"
    if w<.35: return f"({size} - 1 - {v} % {size})"
    if w<.55:
        k=r.choice([3,5,7,12]); b=r.randint(0,40); c=r.randint(0,30)
        return f"((({v} &* {k}) &+ {b} &- {c}) & 0x7fffffff) % {size}"
    if w<.7 and l<=size: return v
    if w<.85 and l<size: return f"({v} + {r.randint(0,size-l)})"
    v2,l2=r.choice(vars_)
    return f"(({v} &* {r.randint(2,9)} &+ {v2} &* {r.choice([3,6,10])} &+ {r.randint(0,99)}) & 0x7fffffff) % {size}"
def func(f):
    bufs=[]; L=[]
    for _ in range(r.randint(1,3)):
        k=r.choice(KINDS); s=r.choice([17,64,100,333,900]); b=fresh('b'); bufs.append((k,b,s)); L+=make(k,b,s)
    L+=["acc = 0_i64"]
    def body(ind,vars_,depth):
        out=[]; p='  '*ind
        for _ in range(r.randint(1,3)):
            k,b,s=r.choice(bufs); i=index(s,vars_); w=r.random()
            if k=='str': out.append(f"{p}acc = acc &* 31 &+ {b}.byte_at({i}).to_i64")
            elif w<.62: out.append(f"{p}acc = acc &* 31 &+ {read(k,f'{b}[{i}]')}")
            elif w<.8 and k in('ai64','pi64'): out.append(f"{p}{b}[{i}] = {b}[{index(s,vars_)}] &+ (acc & 255)")
            elif w<.9 and k in('astr','aobj'):
                t=fresh('t'); a=fresh('x'); c=fresh('y')
                out+= [f"{p}{a} = {i}",f"{p}{c} = {index(s,vars_)}",f"{p}{t} = {b}[{a}]",f"{p}{b}[{a}] = {b}[{c}]",f"{p}{b}[{c}] = {t}",f"{p}acc = acc &+ {read(k,t)}"]
            elif w<.95 and k=='aobj': out.append(f"{p}{b}[{i}] = Node.new(acc & 1023)")
            elif k=='aobj':
                t=fresh('t'); out+=[f"{p}{t} = {b}[{i}]",f"{p}while (nx = {t}.after).is_a?(Node)",f"{p}  {t} = nx",f"{p}end",f"{p}acc = acc ^ {t}.value"]
            else: out.append(f"{p}acc = acc ^ {read(k,f'{b}[{i}]')}")
        if r.random()<.15: out.append(f"{p}acc = acc &+ apart(acc)")
        return out
    def loop(ind,vars_,depth,turns):
        i=fresh('i'); p='  '*ind; lim=turns; out=[]
        if r.random()<.7: out+=[f"{p}{i} = 0",f"{p}while {i} < {lim}"]; stp=f"{p}  {i} += 1"
        else: out+=[f"{p}{i} = {lim-1}",f"{p}while {i} >= 0"]; stp=f"{p}  {i} -= 1"
        vs=vars_+[(i,lim)]; out+=body(ind+1,vs,depth)
        if depth>0: out+=loop(ind+1,vs,depth-1,r.choice([7,16,40]))
        out+=[stp,f"{p}end"]; return out
    for _ in range(r.randint(1,2)):
        d=r.randint(0,2); L+=loop(0,[('s0',1000)],d,{0:60000,1:3000,2:150}[d])
    return f"@[NoInline]\ndef {f}(s : Int64) : Int64\n  s0 = (s & 511).to_i32\n"+'\n'.join('  '+l for l in L)+"\n  acc\nend\n"
print('''@[Unsafe("buffers of raw memory")]
import std/int
import std/gc::{GC}

class Node
  property value : Int64
  property after : Node?

  def initialize(@value : Int64)
    @after = @value & 3 == 1 ? Node.new(@value &* 4) : nil
  end
end

struct Rec
  getter a : Int64
  getter node : Node
  getter f : Float64

  def initialize(@a : Int64, @node : Node, @f : Float64)
  end
end

@[NoInline]
def built(size : Int32) : String
  String.build { |io| size.times { |i| io << (i % 10) } }
end

@[NoInline]
def apart(x : Int64) : Int64
  x & 1023
end

STOP = Atomic(Int32).new(0)
''')
F=[f"f{k}" for k in range(8)]
for f in F: print(func(f))
print('''
def churn : Int64
  sum = 0_i64
  [2, 3, 5, 8, 16, 33, 70, 128, 260, 600, 1100].each do |size|
    12.times do
      p = Pointer(Int64).malloc(size.to_u64)
      size.times { |i| p[i] = 0x0101010101010101_i64 }
      sum = sum &+ p[size - 1]
      n = Node.new(0x7777777_i64 &* size.to_i64)
      sum = sum &+ n.value
    end
  end
  sum
end

alone = Program.args.size > 0
other = alone ? nil : IyiThread.start do
  while STOP.get == 0
    GC.collect
    churn
  end
end
''')
for k,f in enumerate(F): print(f"4.times {{ |k| puts \"{f} #{{{f}(k.to_i64 &* 77 &+ {k})}}\" }}")
print("STOP.set(1)\nother.join if other")
