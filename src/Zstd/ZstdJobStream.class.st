"
I am one stream of the `ZstdPlugin` (a compressor or a decompressor), driven from the image: the facade `Zstd`, `ZstdWriteStream` and `ZstdReadStream` build on me. Each input chunk I am given (at most 1 MiB, copied by the plugin at the submit) becomes one `AsyncJob` of the stream's lane: natively the VM's pool runs it on a thread while the image keeps running; with `AsyncJobs threads: 0` and on WebAssembly the VM thread runs it in slices. The jobs of a stream run one at a time, in submit order. Their output stays in C memory until I take it into ByteArrays that the image allocates, in pieces of at most `takeUnit` bytes (256 KiB), so that no copy holds the VM thread long.

- `submit:from:to:end:` submits a chunk (end: the last one; a submit refused because the stream is broken first waits for my jobs, so that the failure of the earlier one that broke it is signalled with its code rather than the refusal); `jobs` are the jobs not yet waited for; `waitOldest` waits for the first (a failure of it signals the `ZstdError` of its code in the waiting process, a job of an earlier session `ZstdStale`), `waitAll` for all;
- `outputSize`, `takeChunk`, `takeInto:at:`, `takeInto:at:count:`, `takeScratch` take the output; `contents` (`contentsPrefixedBy:`) answers all of it as one ByteArray, allocated once, and `writeOutputTo:` writes it to a stream; the output stays in C memory until then, unless it grows above `heldOutputLimit` (64 MiB), when `spillIfLarge` moves it into the image;
- `free` frees the stream (idempotent; the plugin cancels its jobs and frees its zstd context in a last job on the pool's thread); `abandon` also discards my jobs (an unwind: a terminated caller leaves no job);
- `submitResultJob:from:to:` submits the last chunk as an `AsyncJob` whose owner is me and whose result is everything I made (`collectAsyncJob:`), for `Zstd compressAsync:level:` and `decompressAsync:maxSize:`; such a stream is freed when its result is collected or the job fails or is cancelled, and registers a `ZstdStreamFinalizer` (`registerFinalizer`), which frees it if the image drops the job without collecting its result.

I belong to the session I was opened in: in a later one every use signals `ZstdStale`.

`recordPausesDuring:` records, while a block runs, the microseconds of each call that holds the VM thread (each primitive: the submits, the takes, the allocations of the output, each copy of a piece of it, the synchronous primitives): the gate's measurement M4.
"
Class {
	#name : 'ZstdJobStream',
	#superclass : 'Object',
	#instVars : [
		'handle',
		'session',
		'kind',
		'jobs',
		'resultJob',
		'finalizer',
		'spill',
		'spilled',
		'scratch',
		'ended'
	],
	#classVars : [
		'PauseLog'
	],
	#category : 'Zstd-Streams',
	#package : 'Zstd',
	#tag : 'Streams'
}

{ #category : 'instance creation' }
ZstdJobStream class >> compressorLevel: level workers: workers checksum: aBoolean pledgedSize: size [
	"A new compressor stream; size is the input's size, or -1 when unknown"

	^ self new
		  setHandle: (self timed: [ ZstdPrimitives primCompressorNew: level workers: workers checksum: aBoolean pledgedSize: size ])
		  kind: #compressor
]

{ #category : 'instance creation' }
ZstdJobStream class >> decompressorMaxSize: maxSize windowLogMax: windowLog [
	"A new decompressor stream that answers at most maxSize bytes; windowLog 0 (27) or 10 .. 27"

	^ self new
		  setHandle: (self timed: [ ZstdPrimitives primDecompressorNew: maxSize windowLogMax: windowLog ])
		  kind: #decompressor
]

{ #category : 'accessing' }
ZstdJobStream class >> heldOutputLimit [
	"The output a stream may hold in C memory before spill moves it into the image"

	^ 64 * 1048576
]

{ #category : 'measuring' }
ZstdJobStream class >> recordPausesDuring: aBlock [
	"The microseconds of each call that held the VM thread while aBlock ran, in order (an OrderedCollection)"

	| saved log |
	saved := PauseLog.
	log := PauseLog := OrderedCollection new.
	aBlock ensure: [ PauseLog := saved ].
	^ log
]

{ #category : 'accessing' }
ZstdJobStream class >> submitUnit [
	"The largest chunk of input a job takes (the plugin's ZS_SUBMIT_MAX)"

	^ 1048576
]

{ #category : 'accessing' }
ZstdJobStream class >> takeUnit [
	"The largest piece of output taken or copied at once (256 KiB), so that no single call holds the VM thread long"

	^ 262144
]

{ #category : 'measuring' }
ZstdJobStream class >> timed: aBlock [
	"The value of aBlock, a call that holds the VM thread; its microseconds are recorded when recordPausesDuring: runs"

	| start answer |
	PauseLog ifNil: [ ^ aBlock value ].
	start := Time microsecondClockValue.
	answer := aBlock value.
	PauseLog ifNotNil: [ :log | log add: Time microsecondClockValue - start ].
	^ answer
]

{ #category : 'actions' }
ZstdJobStream >> abandon [
	"Free me and discard my jobs (an unwind): no job of mine is left in the VM, even when freeing fails"

	| pending |
	pending := jobs.
	jobs := OrderedCollection new.
	[ self free ] ensure: [
		pending do: [ :each | each discard ].
		resultJob ifNotNil: [ :job | job isDone ifFalse: [ job discard ] ] ]
]

{ #category : 'private' }
ZstdJobStream >> checkSession [

	session == Smalltalk session ifFalse: [
		handle := nil.
		^ ZstdStale signal ]
]

{ #category : 'owner protocol' }
ZstdJobStream >> collectAsyncJob: aJob [
	"The result of a job of mine: everything I made for my result job (then I am freed), the value of its record for the others"

	aJob == resultJob ifFalse: [ ^ aJob finishedValue ].
	^ [ self contents ] ensure: [
		  jobs := OrderedCollection new.
		  self free ]
]

{ #category : 'owner protocol' }
ZstdJobStream >> errorTextFor: anInteger [
	"The text of the failure code anInteger of a job of mine: for a stream broken by an earlier job (-2005), that job's failure too"

	| text |
	text := Zstd errorTextFor: anInteger.
	anInteger = -2005 ifFalse: [ ^ text ].
	jobs do: [ :each |
		(each state == #failed and: [ each finishedValue ~= -2005 ]) ifTrue: [
			^ text , ': ' , (Zstd errorTextFor: each finishedValue) , ' (' , each finishedValue printString , ')' ] ].
	^ text
]

{ #category : 'actions' }
ZstdJobStream >> free [
	"Free my C side now (the plugin cancels my jobs and frees my zstd context on the pool's thread); idempotent"

	| freeing |
	freeing := handle.
	handle := nil.
	finalizer ifNotNil: [ :each |
		each forget.
		finalizer := nil ].
	freeing ifNil: [ ^ self ].
	session == Smalltalk session ifFalse: [ ^ self ].
	"a stream of an earlier load of the plugin (unloaded since: its shutdown freed every stream) is not found: nothing is left to free (primStreamFree: answers false); without the plugin nothing is left either. Any other failure is signalled"
	[ self class timed: [ ZstdPrimitives primStreamFree: freeing ] ]
		on: ZstdUnavailable
		do: [ :error | ^ error return: self ].
	"with AsyncJobs threads: 0 the stream's last job (which frees its zstd context and its output) waits for the stepper: wake it"
	AsyncJobs kickStepper
]

{ #category : 'accessing' }
ZstdJobStream >> handle [

	^ handle
]

{ #category : 'testing' }
ZstdJobStream >> isFree [

	^ handle isNil
]

{ #category : 'accessing' }
ZstdJobStream >> jobs [
	"The jobs submitted and not yet waited for, oldest first"

	^ jobs
]

{ #category : 'accessing' }
ZstdJobStream >> kind [
	"#compressor or #decompressor"

	^ kind
]

{ #category : 'accessing' }
ZstdJobStream >> outputSize [
	"The bytes made and not taken"

	self checkSession.
	handle ifNil: [ ^ 0 ].
	^ self class timed: [ ZstdPrimitives primStreamOutputSize: handle ]
]

{ #category : 'private' }
ZstdJobStream >> registerFinalizer [
	"Free me when the image collects me while I am not free (an AsyncJob of mine dropped without its result)"

	finalizer := ZstdStreamFinalizer handle: handle session: session.
	FinalizationRegistry default add: self finalizer: finalizer
]

{ #category : 'initialization' }
ZstdJobStream >> setHandle: anInteger kind: aSymbol [

	handle := anInteger.
	kind := aSymbol.
	session := Smalltalk session.
	jobs := OrderedCollection new.
	spill := OrderedCollection new.
	spilled := 0
]

{ #category : 'actions' }
ZstdJobStream >> submit: bytes from: start to: stop end: aBoolean [
	"Submit bytes from start to stop (at most 1 MiB) as a job of my lane (aBoolean: my last input); answer the AsyncJob"

	| job |
	job := AsyncJobs newJobFor: self collects: false.
	self submitJob: job input: bytes from: start to: stop end: aBoolean.
	^ job
]

{ #category : 'private' }
ZstdJobStream >> submitJob: job input: bytes from: start to: stop end: aBoolean [

	self checkSession.
	handle ifNil: [ ^ ZstdError signal: 'the zstd stream is closed' ].
	[
	job submitWith: [ :key |
		self class timed: [ ZstdPrimitives primStreamSubmit: handle input: bytes from: start to: stop end: aBoolean key: key ] ] ]
		on: ZstdError
		do: [ :error |
			"the plugin refuses a submit once an earlier job of mine failed (the stream is broken): that job's failure, with its code, is the error, and it may come first (a step that fails at once, as one the budget refuses), so my jobs are waited for before the refusal is passed on; any other refusal (a bad argument, no C memory, a submit after my last input) is passed on at once"
			(error tag == #'inappropriate operation' and: [ ended ~~ true ]) ifTrue: [ self waitAll ].
			error pass ].
	aBoolean ifTrue: [ ended := true ].
	jobs addLast: job
]

{ #category : 'actions' }
ZstdJobStream >> submitResultJob: bytes from: start to: stop [
	"Submit my last input as an AsyncJob whose result is everything I made (collected once, then I am freed)"

	resultJob := AsyncJobs newJobFor: self collects: true.
	self submitJob: resultJob input: bytes from: start to: stop end: true.
	"a result job that fails or is cancelled has no result to collect: free me then"
	resultJob whenDone: [ :job | job state == #done ifFalse: [ self free ] ].
	^ resultJob
]

{ #category : 'taking' }
ZstdJobStream >> contents [
	"Everything made so far (and spilled), as one ByteArray"

	^ self contentsPrefixedBy: #[  ]
]

{ #category : 'taking' }
ZstdJobStream >> contentsPrefixedBy: aByteArray [
	"aByteArray followed by everything made so far (and spilled), as one ByteArray allocated once: the spilled pieces and the output still in C memory are copied into it a piece of at most takeUnit bytes at a time, so that no single call holds the VM thread long; the output in C memory goes straight into it (the plugin's memcpy)"

	| held answer index |
	held := self outputSize.
	answer := self class timed: [ ByteArray new: aByteArray size + spilled + held ].
	answer replaceFrom: 1 to: aByteArray size with: aByteArray startingAt: 1.
	index := aByteArray size + 1.
	spill do: [ :each |
		self class timed: [ answer replaceFrom: index to: index + each size - 1 with: each startingAt: 1 ].
		index := index + each size ].
	spill := OrderedCollection new.
	spilled := 0.
	[ index <= answer size ] whileTrue: [
		| count |
		count := self takeInto: answer at: index count: self class takeUnit.
		count = 0 ifTrue: [ ^ ZstdError signal: 'the zstd stream gave less output than it had' ].
		index := index + count ].
	^ answer
]

{ #category : 'taking' }
ZstdJobStream >> spillIfLarge [
	"Move the output held in C memory into the image, in pieces, when it is above heldOutputLimit (a long stream must not hold its whole output against the plugin's budget)"

	self outputSize > self class heldOutputLimit ifFalse: [ ^ self ].
	[ (self takeChunk) ifNil: [ ^ self ] ifNotNil: [ :chunk |
		spill add: chunk.
		spilled := spilled + chunk size ] ] repeat
]

{ #category : 'taking' }
ZstdJobStream >> spilled [
	"The output moved into the image by spillIfLarge and not yet answered"

	^ spilled
]

{ #category : 'taking' }
ZstdJobStream >> takeChunk [
	"A ByteArray of the output made so far (at most takeUnit bytes), or nil when there is none"

	| size chunk |
	size := self outputSize min: self class takeUnit.
	size = 0 ifTrue: [ ^ nil ].
	chunk := self class timed: [ ByteArray new: size ].
	(self takeInto: chunk at: 1) = size ifFalse: [ ^ ZstdError signal: 'the zstd stream gave less output than it had' ].
	^ chunk
]

{ #category : 'taking' }
ZstdJobStream >> takeScratch [
	"Take at most takeUnit bytes of the output made so far into my scratch buffer (allocated once): the count"

	scratch ifNil: [ scratch := ByteArray new: self class takeUnit ].
	^ self takeInto: scratch at: 1
]

{ #category : 'taking' }
ZstdJobStream >> takeInto: aByteArray at: index [
	"Copy as much output as fits into aByteArray from index on: the count"

	self checkSession.
	handle ifNil: [ ^ 0 ].
	^ self class timed: [ ZstdPrimitives primStreamTake: handle into: aByteArray at: index ]
]

{ #category : 'taking' }
ZstdJobStream >> takeInto: aByteArray at: index count: anInteger [
	"Copy at most anInteger bytes of the output into aByteArray from index on: the count"

	self checkSession.
	handle ifNil: [ ^ 0 ].
	^ self class timed: [ ZstdPrimitives primStreamTake: handle into: aByteArray at: index count: anInteger ]
]

{ #category : 'taking' }
ZstdJobStream >> writeOutputTo: aBinaryWriteStream [
	"Write everything made so far to aBinaryWriteStream, at most takeUnit bytes at a time through my scratch buffer"

	| count |
	[ (count := self takeScratch) > 0 ] whileTrue: [ aBinaryWriteStream next: count putAll: scratch startingAt: 1 ]
]

{ #category : 'waiting' }
ZstdJobStream >> waitAll [
	"Wait for every job submitted"

	[ jobs isEmpty ] whileFalse: [ self waitOldest ]
]

{ #category : 'waiting' }
ZstdJobStream >> waitOldest [
	"Wait for the oldest job not yet waited for; its failure signals the ZstdError of its code, a job of an earlier session of the image (AsyncJobStale: the image was saved and started again while it ran) ZstdStale, and a cancelled job (the plugin unloaded while it waited: AsyncJobs' value -4, ASYNC_E_CLOSING; or a cancel) a ZstdError, so that `on: ZstdError` catches every one"

	| job |
	job := jobs first.
	[ job wait ]
		on: AsyncJobFailed , AsyncJobStale , AsyncJobCancelled
		do: [ :error |
			(error isKindOf: AsyncJobStale) ifTrue: [ ^ ZstdStale signal ].
			(error isKindOf: AsyncJobCancelled) ifTrue: [
				^ ZstdError signal: (job finishedValue = -4
						   ifTrue: [ 'the ZstdPlugin was unloaded while a job of the zstd stream ran' ]
						   ifFalse: [ 'a job of the zstd stream was cancelled' ]) ].
			ZstdError signalCode: error code ].
	jobs removeFirst
]
