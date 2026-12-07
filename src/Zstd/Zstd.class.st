"
I am the facade of zstd 1.6.0 (https://facebook.github.io/zstd), on my class side, run in C by the `ZstdPlugin` of the VM on its asynchronous jobs (package `AsyncJobs` of vm-plugins-primitives.st).

```
compressed := Zstd compress: bytes.                    ""level 3""
compressed := Zstd compress: bytes level: 19.
bytes := Zstd decompress: compressed maxSize: 100 * 1024 * 1024.
job := Zstd compressAsync: bytes level: 3.             ""an AsyncJob: job wait answers the ByteArray""
(ZstdWriteStream on: aBinaryWriteStream) level: 3; nextPutAll: bytes; close.
(ZstdReadStream on: aBinaryReadStream maxSize: 1 << 30) upToEnd.
```

- `compress:`, `compress:level:`, `compress:level:workers:`: one zstd frame (with the input's size and a checksum). An input of at most 256 KiB is compressed by one synchronous call; a larger one by jobs of 1 MiB each (three submitted ahead), which natively run on the VM's pool of threads while the image keeps running: the CALLER waits, the image does not. The output of the jobs stays in C memory (up to 64 MiB, then it is moved into the image) and is answered at the end as one ByteArray, allocated once and filled 256 KiB at a time, so that no single call holds the VM thread long. `workers:` (0 by default, at most `maxWorkers`) lets zstd itself compress with that many more threads (natively; 0 on WebAssembly). The frames made with workers differ from those made without; both decompress the same;
- `decompress:maxSize:`: the cap is mandatory (a small input may expand to gigabytes): beyond it `ZstdLimitExceeded`; every frame of the input is decompressed, one after the other. An input of at most 256 KiB whose frames declare a size of at most 1 MiB is decompressed by one synchronous call; else by jobs;
- `compressAsync:level:` (`compressAsync:level:workers:`), `decompressAsync:maxSize:`: the same work as an `AsyncJob` the caller holds, whose result (`wait`, `result`, `whenDone:`) is the ByteArray; its failure is an `AsyncJobFailed` whose `code` is the plugin's (a job that fails while the input is still being submitted, at once as one that the budget of held C memory refuses, breaks the stream: the `...Async:` call itself then signals that job's `ZstdError`, with its code);
- `isAvailable` (the `ZstdPlugin` protocol 1 and the `AsyncJobsPlugin`), `version` ('1.6.0'), `versionNumber` (10600), `minLevel`, `maxLevel`, `defaultLevel`, `maxWorkers`, `info` (a Dictionary of the plugin's counters), `contentSizeOf:` (the size the frames declare, or nil), `errorTextFor:` (the plugin's name of a code).

Without the plugin, everything but `isAvailable` signals `ZstdUnavailable`: there is no zstd in Smalltalk. The errors of the data signal `ZstdError` (`code` -1001 .. -1999 for zstd's, -2001 .. for the plugin's; see `ZstdError`); a synchronous form or a stream of an earlier session of the image signals `ZstdStale`, a `ZstdError` too. Only the `AsyncJob` of the `...Async:` forms signals the errors of AsyncJobs (`AsyncJobFailed`, `AsyncJobCancelled`, `AsyncJobStale`).

The synchronous forms that use jobs (`compress:...` and `decompress:maxSize:` beyond the synchronous sizes, `ZstdWriteStream>>#close`) cancel and discard their jobs and free their stream when the caller unwinds or is terminated: they leave no job behind. The jobs of the `...Async:` forms belong to whoever holds them.

What the plugin holds in C (inputs, outputs not yet taken, zstd's contexts) counts against one budget (`info at: #budget`: 2 GiB natively, 256 MiB on WebAssembly); beyond it a submit or a step fails with -2002. With `workers:` the budget counts zstd's estimate of each worker's context, which is short of what zstd's multithreaded compressor holds at the low levels (at level 3 with 1 to 4 workers 43-98 MB held, 7-18 MB counted): a known undercount, documented and left for later.

For an output of tens of megabytes read a `ZstdReadStream` into a buffer of your own (`readInto:startingAt:count:`): a one-shot answer is one ByteArray of the whole size, and allocating it holds the VM thread and can start a global collection (gate G-A's M5: 40-43 % of a ticker's idle rate for a 47 MB answer after a global GC, 97-100 % read 1 MiB at a time).
"
Class {
	#name : 'Zstd',
	#superclass : 'Object',
	#category : 'Zstd-Core',
	#package : 'Zstd',
	#tag : 'Core'
}

{ #category : 'private' }
Zstd class >> checkAvailable [

	self isAvailable ifFalse: [ ^ ZstdUnavailable signal ]
]

{ #category : 'private' }
Zstd class >> checkBytes: bytes [
	"bytes itself when it is a ByteArray or a ByteString, the primitives' sources; a copy as a ByteArray of a ByteSymbol or an instance of a subclass of ByteArray; else signal ZstdError"

	(bytes class == ByteArray or: [ bytes class == ByteString ]) ifTrue: [ ^ bytes ].
	((bytes isKindOf: ByteArray) or: [ bytes isString and: [ bytes isByteString ] ]) ifTrue: [ ^ bytes asByteArray ].
	^ ZstdError signal: 'zstd works on a ByteArray or a ByteString, not on ' , bytes class name
]

{ #category : 'private' }
Zstd class >> checkLevel: level workers: workers [

	(level isInteger and: [ level between: self minLevel and: self maxLevel ]) ifFalse: [
		^ ZstdError signal: 'the levels of zstd are ' , self minLevel printString , ' to ' , self maxLevel printString , ', not ' , level printString ].
	(workers isInteger and: [ workers >= 0 ]) ifFalse: [ ^ ZstdError signal: 'the workers are 0 or more, not ' , workers printString ]
]

{ #category : 'private' }
Zstd class >> checkMaxSize: maxSize [

	(maxSize isInteger and: [ maxSize >= 0 and: [ maxSize <= SmallInteger maxVal ] ]) ifFalse: [
		^ ZstdError signal: 'the cap of a decompression is a size (0 or more), not ' , maxSize printString ]
]

{ #category : 'compressing' }
Zstd class >> compress: bytes [
	"One zstd frame of bytes (a ByteArray or a ByteString) at the default level, 3"

	^ self compress: bytes level: self defaultLevel
]

{ #category : 'compressing' }
Zstd class >> compress: bytes level: level [
	"One zstd frame of bytes at level (minLevel .. maxLevel; 3 is zstd's default, 19 its usual best)"

	^ self compress: bytes level: level workers: 0
]

{ #category : 'compressing' }
Zstd class >> compress: bytes level: level workers: workers [
	"One zstd frame of bytes at level; above 256 KiB, by jobs on the VM's pool, zstd itself using workers more threads (at most maxWorkers)"

	| source |
	self checkAvailable.
	source := self checkBytes: bytes.
	self checkLevel: level workers: workers.
	^ source size <= self maxSynchronousSize
		  ifTrue: [ self compressSynchronously: source level: level ]
		  ifFalse: [ self compressStreamed: source level: level workers: (workers min: self maxWorkers) ]
]

{ #category : 'compressing' }
Zstd class >> compressAsync: bytes level: level [
	"An AsyncJob whose result is the zstd frame of bytes at level"

	^ self compressAsync: bytes level: level workers: 0
]

{ #category : 'compressing' }
Zstd class >> compressAsync: bytes level: level workers: workers [
	"An AsyncJob whose result is the zstd frame of bytes at level, made by jobs on the VM's pool (zstd using workers more threads). The whole input is copied into C memory at once"

	| source stream |
	self checkAvailable.
	source := self checkBytes: bytes.
	self checkLevel: level workers: workers.
	stream := ZstdJobStream
		          compressorLevel: level
		          workers: (workers min: self maxWorkers)
		          checksum: true
		          pledgedSize: source size.
	^ self submitAll: source to: stream
]

{ #category : 'private' }
Zstd class >> compressStreamed: source level: level workers: workers [
	"One frame of source, by jobs of at most 1 MiB, at most jobsInFlight of them submitted ahead; the output is answered at the end as one ByteArray"

	| stream |
	stream := ZstdJobStream
		          compressorLevel: level
		          workers: workers
		          checksum: true
		          pledgedSize: source size.
	^ [ [ self run: stream on: source ] ifCurtailed: [ stream abandon ] ] ensure: [ stream free ]
]

{ #category : 'private' }
Zstd class >> compressSynchronously: source level: level [

	| buffer size |
	buffer := ZstdJobStream timed: [ ByteArray new: (ZstdPrimitives primCompressBound: source size) ].
	size := ZstdJobStream timed: [ ZstdPrimitives primCompress: source from: 1 to: source size level: level into: buffer ].
	size < 0 ifTrue: [ ^ ZstdError signalCode: size ].
	^ ZstdJobStream timed: [ buffer copyFrom: 1 to: size ]
]

{ #category : 'accessing' }
Zstd class >> contentSizeOf: bytes [
	"The decompressed size that the frames of bytes declare, or nil when one does not say (or bytes is larger than 256 KiB); signal ZstdError when bytes is not zstd"

	| source size |
	self checkAvailable.
	source := self checkBytes: bytes.
	source size > self maxSynchronousSize ifTrue: [ ^ nil ].
	size := ZstdJobStream timed: [ ZstdPrimitives primContentSize: source from: 1 to: source size ].
	size = -1 ifTrue: [ ^ nil ].
	size < 0 ifTrue: [ ^ ZstdError signalCode: size ].
	^ size
]

{ #category : 'decompressing' }
Zstd class >> decompress: bytes maxSize: maxSize [
	"The bytes of every zstd frame of bytes, one after the other, as a ByteArray of at most maxSize bytes (ZstdLimitExceeded beyond)"

	| source declared |
	self checkAvailable.
	source := self checkBytes: bytes.
	self checkMaxSize: maxSize.
	declared := source size <= self maxSynchronousSize
		            ifTrue: [ self contentSizeOf: source ]
		            ifFalse: [ nil ].
	(declared notNil and: [ declared > maxSize ]) ifTrue: [
		^ ZstdLimitExceeded new
			  code: -2001;
			  signal: (self errorTextFor: -2001) ].
	(declared notNil and: [ declared <= self maxSynchronousOutput ]) ifTrue: [
		^ self decompressSynchronously: source size: declared ].
	^ self decompressStreamed: source maxSize: maxSize declared: declared
]

{ #category : 'decompressing' }
Zstd class >> decompressAsync: bytes maxSize: maxSize [
	"An AsyncJob whose result is the bytes of every zstd frame of bytes, at most maxSize of them (the job fails with the code -2001 beyond). The whole input is copied into C memory at once, and the whole output stays there until the result is collected (nothing is moved into the image, unlike decompress:maxSize: past 64 MiB): it counts in full in the plugin's budget of held C memory (info at: #budget, 2 GiB natively, 256 MiB on WebAssembly), and the job fails with the code -2002 when it passes what is left of it, whatever maxSize"

	| source stream |
	self checkAvailable.
	source := self checkBytes: bytes.
	self checkMaxSize: maxSize.
	stream := ZstdJobStream decompressorMaxSize: maxSize windowLogMax: 0.
	^ self submitAll: source to: stream
]

{ #category : 'private' }
Zstd class >> decompressStreamed: source maxSize: maxSize declared: declared [
	"Decompress by jobs of at most 1 MiB of input, at most jobsInFlight of them submitted ahead; the output is answered at the end as one ByteArray. When the frames declared their size, it is the cap"

	| stream answer |
	stream := ZstdJobStream decompressorMaxSize: (declared ifNil: [ maxSize ]) windowLogMax: 0.
	answer := [ [ self run: stream on: source ] ifCurtailed: [ stream abandon ] ] ensure: [ stream free ].
	(declared notNil and: [ answer size ~= declared ]) ifTrue: [
		^ ZstdError signal: 'the zstd frames declared ' , declared printString , ' bytes and made ' , answer size printString ].
	^ answer
]

{ #category : 'private' }
Zstd class >> decompressSynchronously: source size: anInteger [

	| answer size |
	answer := ZstdJobStream timed: [ ByteArray new: anInteger ].
	size := ZstdJobStream timed: [ ZstdPrimitives primDecompress: source from: 1 to: source size into: answer ].
	size < 0 ifTrue: [ ^ ZstdError signalCode: size ].
	size = anInteger ifFalse: [ ^ ZstdError signal: 'the zstd frames declared ' , anInteger printString , ' bytes and made ' , size printString ].
	^ answer
]

{ #category : 'accessing' }
Zstd class >> defaultLevel [
	"zstd's default level, 3"

	^ ZstdPrimitives staticInfo at: 6
]

{ #category : 'accessing' }
Zstd class >> errorTextFor: anInteger [
	"The plugin's name of the negative code anInteger"

	^ [ ZstdPrimitives primErrorName: anInteger ]
		  on: ZstdError
		  do: [ :error | error return: 'zstd error ' , anInteger printString ]
]

{ #category : 'accessing' }
Zstd class >> info [
	"The plugin, as a Dictionary: #protocol #version #zstdVersion #minLevel #maxLevel #defaultLevel #maxWorkers #heldBytes #budget #openStreams #maxSynchronousSize #stepUnit"

	| slots info |
	self checkAvailable.
	slots := ZstdPrimitives info.
	info := Dictionary new.
	#( #protocol #version #zstdVersion #minLevel #maxLevel #defaultLevel #maxWorkers #heldBytes #budget #openStreams #maxSynchronousSize #stepUnit )
		doWithIndex: [ :name :index | info at: name put: (slots at: index) ].
	^ info
]

{ #category : 'testing' }
Zstd class >> isAvailable [
	"True when the VM has the ZstdPlugin (protocol 1) and the AsyncJobsPlugin it runs its jobs on"

	^ ZstdPrimitives isAvailable and: [ AsyncJobs isAvailable ]
]

{ #category : 'accessing' }
Zstd class >> jobsInFlight [
	"The jobs a synchronous form keeps submitted ahead of the one it waits for"

	^ 3
]

{ #category : 'accessing' }
Zstd class >> maxLevel [

	^ ZstdPrimitives staticInfo at: 5
]

{ #category : 'accessing' }
Zstd class >> maxSynchronousOutput [
	"The largest output of a synchronous decompression"

	^ 1048576
]

{ #category : 'accessing' }
Zstd class >> maxSynchronousSize [
	"The largest input of a synchronous call (256 KiB)"

	^ ZstdPrimitives staticInfo at: 11
]

{ #category : 'accessing' }
Zstd class >> maxWorkers [
	"The most zstd workers a compression may use: min(4, CPUs) natively, 0 on WebAssembly"

	^ ZstdPrimitives staticInfo at: 7
]

{ #category : 'accessing' }
Zstd class >> minLevel [

	^ ZstdPrimitives staticInfo at: 4
]

{ #category : 'private' }
Zstd class >> run: stream on: source [
	"Submit source to stream in chunks of at most 1 MiB, the last one ending the stream, at most jobsInFlight of them ahead of the one waited for; answer everything stream made"

	| unit position stop |
	unit := ZstdJobStream submitUnit.
	position := 0.
	[
	stop := position + unit min: source size.
	stream jobs size >= self jobsInFlight ifTrue: [
		stream waitOldest.
		stream spillIfLarge ].
	stream submit: source from: position + 1 to: stop end: stop = source size.
	position := stop.
	position < source size ] whileTrue.
	[ stream jobs isEmpty ] whileFalse: [
		stream waitOldest.
		stream spillIfLarge ].
	^ stream contents
]

{ #category : 'private' }
Zstd class >> submitAll: source to: stream [
	"Submit all of source to stream, in chunks of at most 1 MiB; answer the job of the last one, whose result is everything stream made"

	| unit position |
	^ [
	  stream registerFinalizer.
	  unit := ZstdJobStream submitUnit.
	  position := 0.
	  [ source size - position > unit ] whileTrue: [
		  stream submit: source from: position + 1 to: position + unit end: false.
		  position := position + unit ].
	  stream submitResultJob: source from: position + 1 to: source size ] ifCurtailed: [ stream abandon ]
]

{ #category : 'accessing' }
Zstd class >> version [
	"zstd's version, '1.6.0'"

	| number |
	number := self versionNumber.
	^ (number // 10000) printString , '.' , (number // 100 \\ 100) printString , '.' , (number \\ 100) printString
]

{ #category : 'accessing' }
Zstd class >> versionNumber [
	"ZSTD_versionNumber(): 10600"

	^ ZstdPrimitives staticInfo at: 3
]
