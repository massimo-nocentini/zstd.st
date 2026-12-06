"
I measure Zstd for the gate G-A of the asynchronous jobs (pharo-vm, `plugins/ZstdPlugin/README.md`), on my class side; `scripts/gate-ga.st` of zstd.st runs the whole gate. Each measurement answers a Dictionary.

- `ticksDuring:` runs a block in the active process while a ticker, one priority above it, counts 1 ms Delays: the ticks per 400 ms tell how much the image could run meanwhile (`idleTicks:` is the baseline: a plain Delay);
- `vmThreadNanoseconds`: the CPU time of the VM thread (Linux: `/proc/thread-self/schedstat`, read by a file primitive on the VM thread), nil elsewhere;
- `compressWithTicker:level:workers:` (M1, M6), `decompressWithTicker:maxSize:` and `readStreamWithTicker:maxSize:` (M5), and `readStreamPiecesWithTicker:maxSize:` (M5 without an answer of the whole size: `readInto:startingAt:count:` 1 MiB at a time into one buffer): the wall time and the ticks;
- `busyLoop:` a CPU-bound Smalltalk loop (`busyIterationsFor:` calibrates it to a duration); `concurrent:level:workers:iterations:` (M2): the compression in a process one priority above the active one while the active process runs the loop, both timed;
- `pausesOf:` (M4): the calls that held the VM thread during a block (`ZstdJobStream recordPausesDuring:`), their sum and their longest, and the VM thread's CPU time;
- `probeRoundTrip:` and `probePipelined:` (M3): the round trip of an `AsyncJobs probe: #noop`, one at a time and many in flight; `zstdRoundTrip:` and `zstdPipelined:` the same with jobs of a zstd stream (one byte each);
- `gzip:` (M7): `GZipWriteStream` over the bytes (through the `ZipPlugin`'s deflate primitive when the VM has it).
"
Class {
	#name : 'ZstdBenchmark',
	#superclass : 'Object',
	#category : 'Zstd-Benchmarks',
	#package : 'Zstd-Benchmarks'
}

{ #category : 'concurrency' }
ZstdBenchmark class >> busyIterationsFor: milliseconds [
	"The iterations of busyLoop: that take about milliseconds here"

	| n ms |
	n := 100000.
	[
	ms := [ self busyLoop: n ] timeToRunWithoutGC.
	ms < 50 ] whileTrue: [ n := n * 2 ].
	^ (n * milliseconds / (ms max: 1)) rounded
]

{ #category : 'concurrency' }
ZstdBenchmark class >> busyLoop: iterations [
	"CPU-bound Smalltalk work that allocates a little: sends, arithmetic and small Arrays"

	| sum |
	sum := 0.
	1 to: iterations do: [ :i |
		| pair |
		pair := Array with: i with: i \\ 7.
		sum := sum + (pair first bitXor: pair last) \\ 1000003 ].
	^ sum
]

{ #category : 'responsiveness' }
ZstdBenchmark class >> compressWithTicker: bytes level: level workers: workers [
	"M1 and M6: Zstd compress: bytes level: level workers: workers in the active process, while a ticker one priority above counts"

	| answer |
	answer := self ticksDuring: [ Zstd compress: bytes level: level workers: workers ].
	answer at: #outputSize put: (answer removeKey: #value) size.
	^ answer
]

{ #category : 'concurrency' }
ZstdBenchmark class >> concurrent: bytes level: level workers: workers iterations: iterations [
	"M2: the compression in a process one priority above the active one, the busy loop in the active process, started together: both wall times in milliseconds"

	| done compressMs loopMs start |
	done := Semaphore new.
	start := Time microsecondClockValue.
	[
	| t0 |
	t0 := Time microsecondClockValue.
	Zstd compress: bytes level: level workers: workers.
	compressMs := Time microsecondClockValue - t0 / 1000.0.
	done signal ] forkAt: Processor activePriority + 1.
	self busyLoop: iterations.
	loopMs := Time microsecondClockValue - start / 1000.0.
	done wait.
	^ Dictionary new
		  at: #compressMs put: compressMs;
		  at: #loopMs put: loopMs;
		  yourself
]

{ #category : 'responsiveness' }
ZstdBenchmark class >> decompressWithTicker: compressed maxSize: maxSize [
	"M5: Zstd decompress: compressed maxSize: maxSize, with the ticker"

	| answer |
	answer := self ticksDuring: [ Zstd decompress: compressed maxSize: maxSize ].
	answer at: #outputSize put: (answer removeKey: #value) size.
	^ answer
]

{ #category : 'baselines' }
ZstdBenchmark class >> gzip: bytes [
	"M7: GZipWriteStream over bytes: the milliseconds and the size of the output"

	| out ms |
	ms := [
	      | gzip |
	      out := WriteStream on: (ByteArray new: bytes size // 3).
	      gzip := GZipWriteStream on: out.
	      gzip nextPutAll: bytes.
	      gzip close ] timeToRun.
	^ Dictionary new
		  at: #ms put: ms asMilliSeconds;
		  at: #outputSize put: out contents size;
		  yourself
]

{ #category : 'responsiveness' }
ZstdBenchmark class >> idleTicks: milliseconds [
	"The ticker's baseline: the ticks during a plain Delay of milliseconds"

	^ self ticksDuring: [ (Delay forMilliseconds: milliseconds) wait ]
]

{ #category : 'vm thread' }
ZstdBenchmark class >> pausesOf: aBlock [
	"M4: the calls that held the VM thread while aBlock ran (their count, sum and longest, in microseconds), the VM thread's CPU time and the wall time"

	| before after log start wall |
	before := self vmThreadNanoseconds.
	start := Time microsecondClockValue.
	log := ZstdJobStream recordPausesDuring: aBlock.
	wall := Time microsecondClockValue - start.
	after := self vmThreadNanoseconds.
	^ Dictionary new
		  at: #pauses put: log size;
		  at: #pauseSumMicroseconds put: (log inject: 0 into: [ :sum :each | sum + each ]);
		  at: #longestPauseMicroseconds put: (log inject: 0 into: [ :max :each | max max: each ]);
		  at: #vmThreadMicroseconds put: ((before notNil and: [ after notNil ]) ifTrue: [ after - before // 1000 ]);
		  at: #wallMicroseconds put: wall;
		  yourself
]

{ #category : 'latency' }
ZstdBenchmark class >> probePipelined: count [
	"M3: count noop probes in flight, then waited for: microseconds per job"

	| start jobs |
	start := Time microsecondClockValue.
	jobs := (1 to: count) collect: [ :i | AsyncJobs probe: #noop arg: 0 ].
	jobs do: [ :each | each wait ].
	^ Time microsecondClockValue - start / count asFloat
]

{ #category : 'latency' }
ZstdBenchmark class >> probeRoundTrip: count [
	"M3: count noop probes, each submitted and waited for: the median microseconds"

	| times |
	(AsyncJobs probe: #noop arg: 0) wait.
	times := (1 to: count) collect: [ :i |
		         | start |
		         start := Time microsecondClockValue.
		         (AsyncJobs probe: #noop arg: 0) wait.
		         Time microsecondClockValue - start ].
	^ times asSortedCollection asArray at: count + 1 // 2
]

{ #category : 'responsiveness' }
ZstdBenchmark class >> readStreamWithTicker: compressed maxSize: maxSize [
	"M5: (ZstdReadStream on: compressed readStream maxSize: maxSize) upToEnd, with the ticker"

	| answer |
	answer := self ticksDuring: [ (ZstdReadStream on: compressed readStream maxSize: maxSize) upToEnd ].
	answer at: #outputSize put: (answer removeKey: #value) size.
	^ answer
]

{ #category : 'responsiveness' }
ZstdBenchmark class >> readStreamPiecesWithTicker: compressed maxSize: maxSize [
	"M5, without one answer of the whole size: a ZstdReadStream read 1 MiB at a time into one buffer (readInto:startingAt:count:) until its end, with the ticker; #outputSize is the bytes read"

	| answer |
	answer := self ticksDuring: [
		          | stream total piece count |
		          stream := ZstdReadStream on: compressed readStream maxSize: maxSize.
		          piece := ByteArray new: 1048576.
		          total := 0.
		          [ (count := stream readInto: piece startingAt: 1 count: piece size) > 0 ] whileTrue: [ total := total + count ].
		          stream close.
		          total ].
	answer at: #outputSize put: (answer removeKey: #value).
	^ answer
]

{ #category : 'responsiveness' }
ZstdBenchmark class >> ticksDuring: aBlock [
	"aBlock's value (#value), its wall time (#ms) and the ticks of a ticker one priority above the active process that waits 1 ms at a time (#ticks, #ticksPer400ms)"

	| ticks done ticker start value ms |
	ticks := 0.
	done := false.
	ticker := [
	          [ done ] whileFalse: [
		          (Delay forMilliseconds: 1) wait.
		          done ifFalse: [ ticks := ticks + 1 ] ] ] forkAt: Processor activePriority + 1.
	start := Time microsecondClockValue.
	value := aBlock value.
	ms := Time microsecondClockValue - start / 1000.0.
	done := true.
	^ Dictionary new
		  at: #value put: value;
		  at: #ms put: ms;
		  at: #ticks put: ticks;
		  at: #ticksPer400ms put: ticks * 400 / ms;
		  yourself
]

{ #category : 'vm thread' }
ZstdBenchmark class >> vmThreadNanoseconds [
	"The CPU time of the VM thread in nanoseconds (Linux: the first field of /proc/thread-self/schedstat, read by a primitive that runs on the VM thread), or nil"

	^ [ ('/proc/thread-self/schedstat' asFileReference readStreamDo: [ :stream | stream upToEnd ]) substrings first asInteger ]
		  on: Error
		  do: [ :error | error return: nil ]
]

{ #category : 'latency' }
ZstdBenchmark class >> zstdPipelined: count [
	"M3: count jobs of one byte on one compressor stream, all in flight, then waited for: microseconds per job"

	| stream start byte |
	byte := #[ 42 ].
	stream := ZstdJobStream compressorLevel: 1 workers: 0 checksum: false pledgedSize: -1.
	^ [
	  start := Time microsecondClockValue.
	  1 to: count do: [ :i | stream submit: byte from: 1 to: 1 end: false ].
	  stream waitAll.
	  Time microsecondClockValue - start / count asFloat ] ensure: [ stream free ]
]

{ #category : 'latency' }
ZstdBenchmark class >> zstdRoundTrip: count [
	"M3: count jobs of one byte on one compressor stream, each submitted and waited for: the median microseconds"

	| stream byte times |
	byte := #[ 42 ].
	stream := ZstdJobStream compressorLevel: 1 workers: 0 checksum: false pledgedSize: -1.
	^ [
	  stream submit: byte from: 1 to: 1 end: false.
	  stream waitAll.
	  times := (1 to: count) collect: [ :i |
		           | start |
		           start := Time microsecondClockValue.
		           stream submit: byte from: 1 to: 1 end: false.
		           stream waitAll.
		           Time microsecondClockValue - start ].
	  times asSortedCollection asArray at: count + 1 // 2 ] ensure: [ stream free ]
]
