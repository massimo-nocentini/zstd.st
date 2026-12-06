"
The tests of the package Zstd. Every test that needs the plugin skips without it (`requirePlugin`: the `ZstdPlugin` and the `AsyncJobsPlugin`); `testUnavailable` runs on every VM (it hides the plugin with `ZstdPrimitives missing:during:`), and `testUnavailableWithoutPlugin` only on a VM without it.

The inputs: `text:` (bytes that compress about 4 times, a fixed sequence), `random:` (bytes that do not compress, a fixed seed). The large ones (above 256 KiB) take the path of the jobs; the round trips run at levels 1, 3, 9 and 19, with 0 and 4 zstd workers (`maxWorkers`), on the pool of threads and, in `testRoundTripsInSlices`, in slice mode (`AsyncJobs threads: 0`). `tearDown` puts the pool's threads back.
"
Class {
	#name : 'ZstdTest',
	#superclass : 'TestCase',
	#instVars : [
		'savedThreads'
	],
	#category : 'Zstd-Tests',
	#package : 'Zstd-Tests'
}

{ #category : 'helpers' }
ZstdTest >> assertNoJobLeftWithin: milliseconds [
	"The VM's pool has no job queued or running and the plugin no stream open, within milliseconds (a freed stream's last job frees its context on the pool's thread)"

	| deadline info |
	deadline := Time millisecondClockValue + milliseconds.
	[
	info := AsyncJobs info.
	((info at: #queued) + (info at: #running) = 0 and: [ (Zstd info at: #openStreams) = 0 ]) or: [
		Time millisecondClockValue > deadline ] ] whileFalse: [ (Delay forMilliseconds: 5) wait ].
	self assert: (info at: #queued) + (info at: #running) equals: 0.
	self assert: (Zstd info at: #openStreams) equals: 0
]

{ #category : 'helpers' }
ZstdTest >> random: size [
	"size bytes that do not compress (a fixed seed)"

	| bytes state |
	bytes := ByteArray new: size.
	state := 16r2545F491.
	1 to: size do: [ :i |
		state := state * 1103515245 + 12345 bitAnd: 16r7FFFFFFF.
		bytes at: i put: (state bitShift: -16) \\ 256 ].
	^ bytes
]

{ #category : 'helpers' }
ZstdTest >> requirePlugin [

	Zstd isAvailable ifFalse: [ self skip: 'the VM has no ZstdPlugin (or no AsyncJobsPlugin)' ]
]

{ #category : 'helpers' }
ZstdTest >> roundTrip: bytes level: level workers: workers [

	| compressed back |
	compressed := Zstd compress: bytes level: level workers: workers.
	self assert: compressed class equals: ByteArray.
	self assert: (compressed first: 4) equals: #[ 16r28 16rB5 16r2F 16rFD ].
	back := Zstd decompress: compressed maxSize: bytes size.
	self assert: back class equals: ByteArray.
	self assert: back size equals: bytes size.
	self assert: back equals: bytes asByteArray.
	^ compressed
]

{ #category : 'running' }
ZstdTest >> setUp [

	super setUp.
	AsyncJobs isAvailable ifTrue: [ savedThreads := AsyncJobs threadsSetting ]
]

{ #category : 'running' }
ZstdTest >> tearDown [

	AsyncJobs isAvailable ifTrue: [
		AsyncJobs threadsSetting = savedThreads ifFalse: [ AsyncJobs threads: savedThreads ] ].
	super tearDown
]

{ #category : 'helpers' }
ZstdTest >> text: size [
	"size bytes of text that compress about 4 times"

	| words out state |
	words := #( 'the ' 'zstd ' 'frame ' 'of ' 'a ' 'stream ' 'job ' 'pool ' 'image ' 'compresses ' 'window ' 'level ' 'thread ' 'slice ' 'chunk ' 'output ' 'input ' 'cap ' 'worker ' 'lane ' 'and ' 'in ' 'to ' 'is ' ) collect: [ :each | each asByteArray ].
	out := WriteStream on: (ByteArray new: size + 16).
	state := 12345.
	[ out position < size ] whileTrue: [
		state := state * 1103515245 + 12345 bitAnd: 16r7FFFFFFF.
		out nextPutAll: (words at: (state bitShift: -16) \\ words size + 1).
		(state bitAnd: 16r1F00) = 0 ifTrue: [ out nextPut: 10 ] ].
	^ out contents first: size
]

{ #category : 'tests' }
ZstdTest >> testArguments [

	self requirePlugin.
	self should: [ Zstd compress: #( 1 2 3 ) ] raise: ZstdError.
	self should: [ Zstd compress: 'abc' asWideString , (String with: (Character value: 300)) ] raise: ZstdError.
	self should: [ Zstd compress: #[ 1 2 3 ] level: 23 ] raise: ZstdError.
	self should: [ Zstd compress: #[ 1 2 3 ] level: 3 workers: -1 ] raise: ZstdError.
	self should: [ Zstd decompress: (Zstd compress: #[ 1 2 3 ]) maxSize: -1 ] raise: ZstdError.
	self should: [ Zstd decompress: (Zstd compress: #[ 1 2 3 ]) maxSize: nil ] raise: ZstdError.
	self should: [ ZstdReadStream on: #[ ] readStream maxSize: nil ] raise: ZstdError.
	"a ByteSymbol is copied"
	self assert: (Zstd decompress: (Zstd compress: #abcabcabc) maxSize: 9) equals: #abcabcabc asByteArray
]

{ #category : 'tests' }
ZstdTest >> testAsync [

	| bytes job compressed back done |
	self requirePlugin.
	bytes := self text: 3 * 1048576 + 17.
	job := Zstd compressAsync: bytes level: 3.
	self assert: (job isKindOf: AsyncJob).
	compressed := job wait.
	self assert: (Zstd decompress: compressed maxSize: bytes size) equals: bytes.
	job := Zstd decompressAsync: compressed maxSize: bytes size.
	done := Semaphore new.
	job whenDone: [ :finished | back := finished result. done signal ].
	self assert: (done waitTimeoutSeconds: 30) not.
	self assert: back equals: bytes.
	"small inputs too, and an empty one"
	self assert: (Zstd decompress: (Zstd compressAsync: #[ 1 2 3 ] level: 1) wait maxSize: 3) equals: #[ 1 2 3 ].
	self assert: (Zstd decompressAsync: (Zstd compressAsync: #[ ] level: 3) wait maxSize: 0) wait equals: #[ ]
]

{ #category : 'tests' }
ZstdTest >> testAsyncFailures [

	| compressed job |
	self requirePlugin.
	compressed := Zstd compress: (self text: 3 * 1048576).
	job := Zstd decompressAsync: compressed maxSize: 1048576.
	[ job wait. self fail: 'the cap was not seen' ]
		on: AsyncJobFailed
		do: [ :error |
			"the job that went past the cap broke the stream, whose last job reports it"
			self assert: (#( -2001 -2005 ) includes: error code).
			self assert: (error messageText includesSubstring: 'limit') ].
	self assertNoJobLeftWithin: 5000
]

{ #category : 'tests' }
ZstdTest >> testBudgetRefusesWorkersWithItsCode [
	"A compression with zstd workers whose context the plugin's budget of held C memory cannot hold (level 22 with 2 workers for 64 MiB: zstd estimates some 2.2 GB, the budget is 2 GiB natively) fails with the code -2002, as every step beyond the budget: the ZstdError of the synchronous form, and the error of compressAsync: (never a ZstdError without a code, the refusal of a later submit)"

	| bytes |
	self requirePlugin.
	Zstd maxWorkers < 2 ifTrue: [ ^ self skip: 'fewer than 2 zstd workers on this VM' ].
	(Zstd info at: #budget) > (1 bitShift: 31) ifTrue: [ ^ self skip: 'a budget above 2 GiB' ].
	bytes := ByteArray new: 64 * 1048576.
	self
		assert: ([ Zstd compress: bytes level: 22 workers: 2. nil ]
				 on: ZstdError
				 do: [ :error | error return: error code ])
		equals: -2002.
	"64 jobs: the first fails with -2002 and breaks the stream; a submit after it signals that failure (a ZstdError of compressAsync:), or the AsyncJob, the last job, fails with -2005 (testAsyncFailures)"
	self assert: (#( -2002 -2005 ) includes: ([ (Zstd compressAsync: bytes level: 22 workers: 2) wait. nil ]
			  on: ZstdError , AsyncJobFailed
			  do: [ :error | error return: error code ])).
	self assertNoJobLeftWithin: 5000
]

{ #category : 'tests' }
ZstdTest >> testBadSubmitDoesNotWaitForTheJobs [
	"A submit that the plugin refuses for another reason than a broken stream (here a bad argument) signals at once: the stream's jobs are not waited for (only the refusal of a stream that an earlier job broke waits for them, to signal that job's failure)"

	| stream |
	self requirePlugin.
	stream := ZstdJobStream compressorLevel: 19 workers: 0 checksum: false pledgedSize: -1.
	[
	stream submit: (self text: 1048576) from: 1 to: 1048576 end: false.
	self should: [ stream submit: (ByteArray new: 10) from: 1 to: 20 end: false ] raise: ZstdError.
	self assert: stream jobs size equals: 1 ] ensure: [ stream abandon ].
	self assertNoJobLeftWithin: 10000
]

{ #category : 'tests' }
ZstdTest >> testCap [

	| bytes compressed |
	self requirePlugin.
	bytes := self text: 100000.
	compressed := Zstd compress: bytes.
	self assert: (Zstd decompress: compressed maxSize: bytes size) equals: bytes.
	self should: [ Zstd decompress: compressed maxSize: bytes size - 1 ] raise: ZstdLimitExceeded.
	[ Zstd decompress: compressed maxSize: 10 ]
		on: ZstdLimitExceeded
		do: [ :error | self assert: error code equals: -2001 ].
	"the jobs' path: a frame that does not declare its size, a large one"
	compressed := self compressWithoutSize: bytes.
	self assert: (Zstd contentSizeOf: compressed) isNil.
	self assert: (Zstd decompress: compressed maxSize: bytes size) equals: bytes.
	self should: [ Zstd decompress: compressed maxSize: bytes size - 1 ] raise: ZstdLimitExceeded.
	bytes := self text: 3 * 1048576.
	compressed := Zstd compress: bytes.
	self should: [ Zstd decompress: compressed maxSize: bytes size - 1 ] raise: ZstdLimitExceeded.
	self should: [ Zstd decompress: compressed maxSize: 0 ] raise: ZstdLimitExceeded.
	self assertNoJobLeftWithin: 5000
]

{ #category : 'tests' }
ZstdTest >> testBomb [
	"64 MiB of zeros in a few KB stop at a cap of 1 MiB without making the rest"

	| compressed start |
	self requirePlugin.
	compressed := self compressStream: [ :stream | 64 timesRepeat: [ stream nextPutAll: (ByteArray new: 1048576) ] ].
	self assert: compressed size < 100000.
	start := Time millisecondClockValue.
	self should: [ Zstd decompress: compressed maxSize: 1048576 ] raise: ZstdLimitExceeded.
	self should: [ (ZstdReadStream on: compressed readStream maxSize: 1048576) upToEnd ] raise: ZstdLimitExceeded.
	self assert: Time millisecondClockValue - start < 5000.
	self assertNoJobLeftWithin: 5000
]

{ #category : 'helpers' }
ZstdTest >> compressStream: aBlock [
	"The frame that a ZstdWriteStream (level 1, no pledged size) makes of what aBlock writes to it"

	| out stream |
	out := WriteStream on: (ByteArray new: 1000).
	stream := (ZstdWriteStream on: out) level: 1; yourself.
	aBlock value: stream.
	stream close.
	^ out contents
]

{ #category : 'helpers' }
ZstdTest >> compressWithoutSize: bytes [

	^ self compressStream: [ :stream | stream nextPutAll: bytes ]
]

{ #category : 'tests' }
ZstdTest >> testContentSize [

	self requirePlugin.
	self assert: (Zstd contentSizeOf: (Zstd compress: (self text: 1000))) equals: 1000.
	self assert: (Zstd contentSizeOf: (Zstd compress: #[ ])) equals: 0.
	self assert: (Zstd contentSizeOf: (self compressWithoutSize: (self text: 1000))) isNil.
	self should: [ Zstd contentSizeOf: #[ 1 2 3 4 5 6 7 8 ] ] raise: ZstdError
]

{ #category : 'tests' }
ZstdTest >> testCorrupt [

	| compressed |
	self requirePlugin.
	compressed := (Zstd compress: (self text: 100000)) copy.
	compressed at: compressed size // 2 put: (compressed at: compressed size // 2) + 1 \\ 256.
	[ Zstd decompress: compressed maxSize: 100000. self fail: 'a corrupt frame was decompressed' ]
		on: ZstdError
		do: [ :error |
			self assert: (error code between: -1999 and: -1001).
			self deny: error messageText isEmpty ].
	"not zstd at all, small and large"
	self should: [ Zstd decompress: #[ 1 2 3 4 5 6 7 8 9 10 ] maxSize: 100 ] raise: ZstdError.
	self should: [ Zstd decompress: (self random: 300000) maxSize: 1000000 ] raise: ZstdError.
	self assertNoJobLeftWithin: 5000
]

{ #category : 'tests' }
ZstdTest >> testEmpty [

	self requirePlugin.
	self roundTrip: #[ ] level: 3 workers: 0.
	self assert: (Zstd decompress: (Zstd compress: '') maxSize: 0) equals: #[ ].
	self assert: (self compressWithoutSize: #[ ]) size > 0.
	self assert: (Zstd decompress: (self compressWithoutSize: #[ ]) maxSize: 0) equals: #[ ].
	self assert: (ZstdReadStream on: (Zstd compress: #[ ]) readStream maxSize: 0) upToEnd equals: #[ ]
]

{ #category : 'tests' }
ZstdTest >> testErrorNames [

	self requirePlugin.
	self assert: (Zstd errorTextFor: -2001) equals: 'the decompressed data is larger than the limit'.
	#( -1 -2 -1020 -2001 -2002 -2003 -2004 -2005 ) do: [ :each |
		self assert: (Zstd errorTextFor: each) isString.
		self deny: (Zstd errorTextFor: each) isEmpty ]
]

{ #category : 'tests' }
ZstdTest >> testExtensions [

	| bytes |
	self requirePlugin.
	bytes := self text: 5000.
	self assert: (bytes zstdCompressed zstdDecompressedMaxSize: 5000) equals: bytes.
	self assert: ((bytes zstdCompressedLevel: 19) zstdDecompressedMaxSize: 5000) equals: bytes.
	self should: [ bytes zstdCompressed zstdDecompressedMaxSize: 4999 ] raise: ZstdLimitExceeded
]

{ #category : 'tests' }
ZstdTest >> testInfo [

	| info |
	self requirePlugin.
	info := Zstd info.
	self assert: (info at: #protocol) equals: 1.
	self assert: (info at: #version) equals: 'ZstdPlugin 1.0'.
	self assert: Zstd versionNumber equals: 10600.
	self assert: Zstd version equals: '1.6.0'.
	self assert: Zstd defaultLevel equals: 3.
	self assert: Zstd maxLevel equals: 22.
	self assert: Zstd minLevel < 0.
	self assert: (Zstd maxWorkers between: 0 and: 4).
	self assert: Zstd maxSynchronousSize equals: 256 * 1024
]

{ #category : 'tests' }
ZstdTest >> testMultipleFrames [

	| a b frames |
	self requirePlugin.
	a := self text: 1000.
	b := self random: 2000.
	frames := (Zstd compress: a) , (self compressWithoutSize: b).
	self assert: (Zstd decompress: frames maxSize: 3000) equals: a , b.
	self assert: (ZstdReadStream on: frames readStream maxSize: 3000) upToEnd equals: a , b.
	"large frames, one after the other"
	a := self text: 1048576 + 5.
	frames := (Zstd compress: a) , (Zstd compress: b).
	self assert: (Zstd decompress: frames maxSize: a size + b size) equals: a , b
]

{ #category : 'tests' }
ZstdTest >> testReadStream [

	| bytes compressed stream piece back count |
	self requirePlugin.
	bytes := self text: 2 * 1048576 + 100.
	compressed := self compressWithoutSize: bytes.
	stream := ZstdReadStream on: compressed readStream maxSize: bytes size.
	self deny: stream atEnd.
	self assert: stream next equals: bytes first.
	self assert: (stream next: 10) equals: (bytes copyFrom: 2 to: 11).
	stream skip: 1048576.
	self assert: (stream next: 5) equals: (bytes copyFrom: 1048588 to: 1048592).
	self assert: stream upToEnd equals: (bytes copyFrom: 1048593 to: bytes size).
	self assert: stream atEnd.
	self assert: stream next isNil.
	self assert: (stream next: 3) equals: #[ ].
	stream close.
	self assert: stream isClosed.
	self assert: (ZstdReadStream on: compressed readStream maxSize: bytes size) upToEnd equals: bytes.
	"readInto:startingAt:count: into one buffer"
	stream := ZstdReadStream on: compressed readStream maxSize: bytes size.
	piece := ByteArray new: 300001.
	back := WriteStream on: (ByteArray new: bytes size).
	self assert: (stream readInto: piece startingAt: 2 count: 0) equals: 0.
	[ (count := stream readInto: piece startingAt: 2 count: 300000) > 0 ] whileTrue: [
		self assert: (count = 300000 or: [ stream atEnd ]).
		back next: count putAll: piece startingAt: 2 ].
	self assert: back contents equals: bytes.
	self assert: (stream readInto: piece startingAt: 1 count: 10) equals: 0.
	"a truncated input"
	self
		should: [ (ZstdReadStream on: (compressed copyFrom: 1 to: compressed size - 10) readStream maxSize: bytes size) upToEnd ]
		raise: ZstdError.
	self assertNoJobLeftWithin: 5000
]

{ #category : 'tests' }
ZstdTest >> testRoundTrips [
	"Levels 1, 3, 9 and 19 with 0 and 4 zstd workers: below 256 KiB (one synchronous call) and above (the jobs)"

	self requirePlugin.
	self roundTripsAtLevels: #( 1 3 9 19 ) workers: { 0. 4 min: Zstd maxWorkers }.
	self assertNoJobLeftWithin: 5000
]

{ #category : 'tests' }
ZstdTest >> testRoundTripsInSlices [
	"The same in slice mode: AsyncJobs threads: 0, the image's stepper runs the steps"

	self requirePlugin.
	(AsyncJobs info at: #mode) == #wasm ifTrue: [ self skip: 'the VM runs the steps on WebAssembly' ].
	AsyncJobs threads: 0.
	self assert: AsyncJobs threads equals: 0.
	self roundTripsAtLevels: #( 1 3 19 ) workers: #( 0 ).
	self assertNoJobLeftWithin: 5000
]

{ #category : 'helpers' }
ZstdTest >> roundTripsAtLevels: levels workers: workerCounts [

	| small large random |
	small := self text: 200000.
	large := self text: 2 * 1048576 + 3.
	random := self random: 1048576 + 7.
	levels do: [ :level |
		workerCounts do: [ :workers |
			self roundTrip: small level: level workers: workers.
			self roundTrip: large level: level workers: workers.
			level < 10 ifTrue: [ self roundTrip: random level: level workers: workers ].
			self roundTrip: (self text: 256 * 1024) level: level workers: workers.
			self roundTrip: (self text: 256 * 1024 + 1) level: level workers: workers ] ]
]

{ #category : 'tests' }
ZstdTest >> testSourceKinds [

	| text |
	self requirePlugin.
	text := (self text: 300000) asString.
	self assert: text class equals: ByteString.
	self assert: (Zstd decompress: (Zstd compress: text) maxSize: text size) equals: text asByteArray.
	self assert: (Zstd decompress: (Zstd compress: 'abc') maxSize: 3) equals: #[ 97 98 99 ]
]

{ #category : 'tests' }
ZstdTest >> testForkedCompressSurvivesGarbageCollection [
	"A synchronous compression in a forked process that nothing references (the main use of the jobs: compressing in the background) is not collected while it waits for its jobs (AsyncJobs holds a job while a process waits for it): it answers its frame, its ensure: block runs, and no stream is left"

	| bytes answer ensured |
	self requirePlugin.
	bytes := self text: 2 * 1048576 + 3.
	ensured := false.
	[ [ answer := Zstd compress: bytes level: 19 ] ensure: [ ensured := true ] ] forkAt: Processor activePriority - 1.
	"let it submit and start its jobs"
	(Delay forMilliseconds: 100) wait.
	Smalltalk garbageCollect; garbageCollect.
	self waitUntil: [ ensured ] within: 8000.
	self assert: (Zstd decompress: answer maxSize: bytes size) equals: bytes.
	self assertNoJobLeftWithin: 5000
]

{ #category : 'tests' }
ZstdTest >> testStaleJobsSignalZstdStale [
	"A synchronous Zstd compress:level: waiting for its jobs when the image starts again (simulated with AsyncJobs forgetSession and startUp: true, as at a resuming start: its jobs become stale) signals ZstdStale, a ZstdError, not AsyncJobs' AsyncJobStale; the job of compressAsync:level: belongs to its caller and signals AsyncJobStale. startUp: true alone does nothing in the session that it already reset (AsyncJobs resets a session once): without forgetSession the compression ran to its end, natively, or past the 5 s of the wait, on WebAssembly"

	| bytes outcome async oldIds started ids submitted |
	self requirePlugin.
	bytes := self text: 8 * 1048576.
	async := Zstd compressAsync: bytes level: 19.
	ids := AsyncJobs classVarNamed: #Ids.
	submitted := ids size.
	started := Semaphore new.
	[
	started signal.
	outcome := [ Zstd compress: bytes level: 19. #done ]
		           on: Error
		           do: [ :error | error ] ] forkAt: Processor activePriority - 1.
	started wait.
	"until it submitted its first job (it has 8 jobs of 1 MiB at level 19 to wait for: seconds of work, natively too)"
	self waitUntil: [ ids size > submitted ] within: 5000.
	self assert: outcome isNil.
	"the VM of this test keeps the jobs that the simulated restart forgets: discard them after"
	oldIds := (AsyncJobs classVarNamed: #Ids) values asArray.
	[
	AsyncJobs forgetSession.
	AsyncJobs startUp: true.
	self waitUntil: [ outcome notNil ] within: 5000.
	self assert: outcome class equals: ZstdStale.
	self assert: (outcome isKindOf: ZstdError).
	self assert: outcome isFromEarlierSession.
	self should: [ async wait ] raise: AsyncJobStale ] ensure: [
		oldIds do: [ :each |
			[ AsyncJobsPrimitives primDiscard: each ]
				on: Error
				do: [ :error | error return: nil ] ].
		async discard.
		async owner free ].
	"the streams were freed by the unwinding (this VM still knows them)"
	self assertNoJobLeftWithin: 10000.
	self assert: (Zstd compress: (self text: 1000)) size > 0
]

{ #category : 'helpers' }
ZstdTest >> waitUntil: aBlock within: milliseconds [

	| deadline |
	deadline := Time millisecondClockValue + milliseconds.
	[ aBlock value ] whileFalse: [
		Time millisecondClockValue > deadline ifTrue: [ ^ self fail: 'timed out' ].
		(Delay forMilliseconds: 5) wait ]
]

{ #category : 'tests' }
ZstdTest >> testTerminatedCompressLeavesNoJob [
	"A process terminated inside Zstd compress:level: (level 19, 8 MiB: seconds of jobs) leaves no job queued or running in the VM, and no stream open"

	| bytes process started |
	self requirePlugin.
	bytes := self text: 8 * 1048576.
	started := Semaphore new.
	process := [
	           started signal.
	           Zstd compress: bytes level: 19 ] forkAt: Processor activePriority - 1.
	started wait.
	"let it submit and start its jobs"
	(Delay forMilliseconds: 300) wait.
	self assert: (AsyncJobs info at: #queued) + (AsyncJobs info at: #running) > 0.
	process terminate.
	self assert: process isTerminated.
	self assertNoJobLeftWithin: 10000
]

{ #category : 'tests' }
ZstdTest >> testTerminatedDecompressLeavesNoJob [

	| bytes compressed process started |
	self requirePlugin.
	bytes := self text: 32 * 1048576.
	compressed := Zstd compress: bytes level: 1.
	started := Semaphore new.
	process := [
	           started signal.
	           Zstd decompress: compressed maxSize: bytes size ] forkAt: Processor activePriority - 1.
	started wait.
	(Delay forMilliseconds: 2) wait.
	process terminate.
	self assertNoJobLeftWithin: 10000.
	"and a write stream"
	process := [
	           | stream |
	           stream := ZstdWriteStream on: (WriteStream on: ByteArray new).
	           stream level: 19.
	           stream nextPutAll: bytes ] forkAt: Processor activePriority - 1.
	(Delay forMilliseconds: 300) wait.
	process terminate.
	self assertNoJobLeftWithin: 10000
]

{ #category : 'tests' }
ZstdTest >> testUnavailable [
	"Without the plugin everything signals ZstdUnavailable"

	ZstdPrimitives missing: true during: [
		self deny: Zstd isAvailable.
		self should: [ Zstd compress: #[ 1 2 3 ] ] raise: ZstdUnavailable.
		self should: [ Zstd compress: (ByteArray new: 1000000) level: 3 ] raise: ZstdUnavailable.
		self should: [ Zstd decompress: #[ 1 2 3 ] maxSize: 10 ] raise: ZstdUnavailable.
		self should: [ Zstd compressAsync: #[ 1 2 3 ] level: 3 ] raise: ZstdUnavailable.
		self should: [ Zstd decompressAsync: #[ 1 2 3 ] maxSize: 3 ] raise: ZstdUnavailable.
		self should: [ Zstd info ] raise: ZstdUnavailable.
		self should: [ Zstd version ] raise: ZstdUnavailable.
		self should: [ #[ 1 2 3 ] zstdCompressed ] raise: ZstdUnavailable.
		self should: [ (ZstdWriteStream on: (WriteStream on: ByteArray new)) nextPutAll: #[ 1 2 3 ]; close ] raise: ZstdUnavailable.
		self should: [ (ZstdReadStream on: #[ 1 2 3 ] readStream maxSize: 10) upToEnd ] raise: ZstdUnavailable ].
	self assert: ZstdUnavailable new messageText notEmpty
]

{ #category : 'tests' }
ZstdTest >> testUnavailableWithoutPlugin [
	"On a VM without the plugin (or without the AsyncJobsPlugin)"

	Zstd isAvailable ifTrue: [ self skip: 'the VM has the ZstdPlugin and the AsyncJobsPlugin' ].
	self should: [ Zstd compress: #[ 1 2 3 ] ] raise: ZstdUnavailable.
	self should: [ Zstd decompress: #[ 1 2 3 ] maxSize: 3 ] raise: ZstdUnavailable.
	self should: [ Zstd compressAsync: (ByteArray new: 1000000) level: 3 ] raise: ZstdUnavailable.
	self should: [ (ZstdWriteStream on: (WriteStream on: ByteArray new)) nextPutAll: #[ 1 2 3 ]; close ] raise: ZstdUnavailable
]

{ #category : 'tests' }
ZstdTest >> testCloseInSlicesRunsWithoutKick [
	"With AsyncJobs threads: 0, a stream closed in the middle of its frame gets its last job (which frees its context and output) run without another call of Zstd: free wakes the stepper"

	| compressed stream |
	self requirePlugin.
	(AsyncJobs info at: #mode) == #wasm ifTrue: [ self skip: 'the VM runs the steps on WebAssembly' ].
	compressed := Zstd compress: (self text: 4 * 1048576) level: 1.
	AsyncJobs threads: 0.
	stream := ZstdReadStream on: compressed readStream maxSize: 1 << 30.
	self assert: (stream next: 10) size equals: 10.
	"the stepper ran the jobs submitted so far and sleeps"
	self waitUntil: [ (AsyncJobs info at: #queued) + (AsyncJobs info at: #running) = 0 ] within: 10000.
	(Delay forMilliseconds: 100) wait.
	stream close.
	self assertNoJobLeftWithin: 2000
]

{ #category : 'tests' }
ZstdTest >> testSliceModeRunsTheNextJobOfALane [
	"threads: 0 while a job of a stream runs on a worker and its next job waits behind it in the stream's lane, with a process already waiting for that next job: when the first one ends, the next one is runnable with no submit, and the dispatcher's drain wakes the stepper for it (AsyncJobs class>>#drainInto:)"

	| data stream first second done |
	self requirePlugin.
	(AsyncJobs info at: #mode) == #wasm ifTrue: [ self skip: 'the VM runs the steps on WebAssembly' ].
	data := self text: 1048576.
	AsyncJobs threads: 2.
	stream := ZstdJobStream compressorLevel: 19 workers: 0 checksum: false pledgedSize: -1.
	[
	first := stream submit: data from: 1 to: data size end: false.
	second := stream submit: data from: 1 to: data size end: true.
	done := Semaphore new.
	[
	[ second wait ]
		on: Error
		do: [ :error | error return: nil ].
	done signal ] forkAt: Processor userSchedulingPriority + 1.
	first isDone ifTrue: [ self skip: 'the first job ended before threads: 0' ].
	AsyncJobs threads: 0.
	self deny: (done waitTimeoutSeconds: 5).
	self assert: second state equals: #done ] ensure: [ stream free ]
]

{ #category : 'tests' }
ZstdTest >> testReadStreamEndAfterRestart [
	"A read stream read to its end answers the end in a later session of the image too (simulated: its zstd stream's session replaced), instead of signalling ZstdStale from upToEnd while atEnd answers true"

	| bytes stream |
	self requirePlugin.
	bytes := self text: 300000.
	stream := ZstdReadStream on: (Zstd compress: bytes) readStream maxSize: bytes size.
	self assert: stream upToEnd equals: bytes.
	(stream instVarNamed: 'stream') instVarNamed: 'session' put: Object new.
	self assert: stream atEnd.
	self assert: stream next isNil.
	self assert: stream upToEnd equals: #[  ].
	self assert: (stream next: 5) equals: #[  ].
	stream := ZstdReadStream on: (Zstd compress: bytes) readStream maxSize: bytes size.
	[ stream next isNil ] whileFalse.
	(stream instVarNamed: 'stream') instVarNamed: 'session' put: Object new.
	self assert: stream upToEnd equals: #[  ]
]

{ #category : 'tests' }
ZstdTest >> testReadStreamHugeCount [
	"next: with a count far above what the frames hold answers what they hold, without allocating the count"

	| bytes stream |
	self requirePlugin.
	stream := ZstdReadStream on: (Zstd compress: 'abc') readStream maxSize: 100.
	self assert: (stream next: SmallInteger maxVal) equals: #[ 97 98 99 ].
	self assert: stream atEnd.
	"a count of two pieces (4 MiB and 1 MiB), and one more than the stream holds"
	bytes := self text: 5 * 1048576 + 5.
	stream := ZstdReadStream on: (Zstd compress: bytes level: 1) readStream maxSize: bytes size.
	self assert: (stream next: 3) equals: (bytes first: 3).
	self assert: (stream next: 5 * 1048576) equals: (bytes copyFrom: 4 to: 5 * 1048576 + 3).
	self assert: (stream next: 1 << 40) equals: (bytes last: 2).
	self assertNoJobLeftWithin: 5000
]

{ #category : 'tests' }
ZstdTest >> testUnloadDuringCompress [
	"Unloading the ZstdPlugin while a synchronous compress:level: waits for its jobs: the caller gets a ZstdError (not AsyncJobs' AsyncJobCancelled, nor a second error while it unwinds), no job is left, and the plugin works again after"

	| bytes errors done |
	self requirePlugin.
	bytes := self text: 4 * 1048576.
	done := false.
	errors := OrderedCollection new.
	[
	[ Zstd compress: bytes level: 19 ]
		on: Exception
		do: [ :error |
			errors add: error.
			error return: nil ].
	done := true ] forkAt: Processor activePriority - 1.
	"let it submit and start its jobs"
	(Delay forMilliseconds: 300) wait.
	self assert: (AsyncJobs info at: #queued) + (AsyncJobs info at: #running) > 0.
	Smalltalk vm unloadModule: 'ZstdPlugin'.
	self waitUntil: [ done ] within: 10000.
	self assert: errors size equals: 1.
	self assert: (errors first isKindOf: ZstdError).
	self assertNoJobLeftWithin: 5000.
	bytes := bytes first: 1048576 + 7.
	self assert: (Zstd decompress: (Zstd compress: bytes level: 1) maxSize: bytes size) equals: bytes
]

{ #category : 'tests' }
ZstdTest >> testFreeSignalsWhatIsNotAStaleHandle [
	"free ignores only a handle the plugin does not know (a stream of an earlier load of the plugin, freed by its shutdown): another failure of primStreamFree: (here a handle that is not an Integer) is signalled, not swallowed"

	| stream |
	self requirePlugin.
	stream := ZstdJobStream new setHandle: 'not a handle' kind: #compressor.
	self should: [ stream free ] raise: ZstdError.
	self assert: stream isFree.
	stream := ZstdJobStream new setHandle: 1 << 40 kind: #compressor.
	stream free.
	self assert: stream isFree
]

{ #category : 'tests' }
ZstdTest >> testUnloadWithOpenReadStream [
	"Unloading the ZstdPlugin while a read stream is open: closing it signals nothing, and reading from another one opened before the unload signals a ZstdError"

	| compressed first second |
	self requirePlugin.
	compressed := Zstd compress: (self text: 4 * 1048576) level: 1.
	first := ZstdReadStream on: compressed readStream maxSize: 1 << 30.
	second := ZstdReadStream on: compressed readStream maxSize: 1 << 30.
	self assert: (first next: 10) size equals: 10.
	self assert: (second next: 10) size equals: 10.
	Smalltalk vm unloadModule: 'ZstdPlugin'.
	first close.
	self assert: first isClosed.
	self should: [ second skip: 4 * 1048576 ] raise: ZstdError.
	second close.
	self assertNoJobLeftWithin: 5000
]

{ #category : 'tests' }
ZstdTest >> testWriteStreamBadLevelStaysOpen [
	"A write stream that fails before its zstd stream exists (an invalid level) is not closed: its settings can be corrected"

	| out stream |
	self requirePlugin.
	out := WriteStream on: ByteArray new.
	stream := ZstdWriteStream on: out.
	stream level: Zstd maxLevel + 1.
	self should: [ stream nextPutAll: 'abc'; close ] raise: ZstdError.
	self deny: stream isClosed.
	stream level: 3.
	stream close.
	self assert: stream isClosed.
	self assert: (Zstd decompress: out contents maxSize: 10) equals: #[ 97 98 99 ]
]

{ #category : 'tests' }
ZstdTest >> testWriteStream [

	| bytes out stream frame |
	self requirePlugin.
	bytes := self text: 3 * 1048576 + 1000.
	out := WriteStream on: (ByteArray new: 1000).
	stream := ZstdWriteStream on: out.
	stream level: 3; workers: (2 min: Zstd maxWorkers); checksum: true.
	stream nextPut: bytes first.
	stream nextPut: (Character value: (bytes at: 2)).
	stream next: 1000 putAll: bytes startingAt: 3.
	stream nextPutAll: (bytes copyFrom: 1003 to: bytes size).
	self should: [ stream level: 5 ] raise: ZstdError.
	stream close.
	stream close.
	self assert: stream isClosed.
	self should: [ stream nextPutAll: #[ 1 ] ] raise: ZstdError.
	frame := out contents.
	self assert: (Zstd contentSizeOf: frame) isNil.
	self assert: (Zstd decompress: frame maxSize: bytes size) equals: bytes.
	"a pledged size goes into the frame"
	out := WriteStream on: ByteArray new.
	(ZstdWriteStream on: out) pledgedSize: 5000; nextPutAll: (bytes first: 5000); close.
	self assert: (Zstd contentSizeOf: out contents) equals: 5000.
	"a pledged size that is not met"
	self
		should: [ (ZstdWriteStream on: (WriteStream on: ByteArray new)) pledgedSize: 5000; nextPutAll: (bytes first: 4000); close ]
		raise: ZstdError.
	self assertNoJobLeftWithin: 5000
]
