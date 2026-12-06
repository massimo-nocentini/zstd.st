"
I compress what I am given into one zstd frame, written to a binary write stream (`on:`), as the image's other compressing streams do.

```
(ZstdWriteStream on: aBinaryWriteStream)
	level: 3; workers: 0; checksum: true;
	nextPutAll: bytes;
	close
```

- `level:` (3 by default), `workers:` (0 by default; at most `Zstd maxWorkers`, 0 on WebAssembly), `checksum:` (true by default), `pledgedSize:` (the size of everything that will be written, stored in the frame; -1, unknown, by default): before the first write;
- `nextPut:` (a byte), `nextPutAll:` (a ByteArray or a ByteString), `next:putAll:startingAt:`;
- `close`: ends the frame, writes the rest of it to the target and frees the stream (the target is not closed). `isClosed`.

I gather the input into chunks of 1 MiB; each becomes a job of my stream's lane (at most two in flight): natively the VM's pool compresses the chunk while the image copies the next one. The output of a job is written to the target when the job ends, by the process that writes to me; so the target sees nothing until the first megabyte. A large `nextPutAll:` is submitted straight from its argument, 1 MiB at a time.

If the writer unwinds or is terminated inside my methods, my jobs are discarded and my stream is freed; a stream dropped without `close` is freed when the image collects it.
"
Class {
	#name : 'ZstdWriteStream',
	#superclass : 'Object',
	#instVars : [
		'target',
		'level',
		'workers',
		'checksum',
		'pledgedSize',
		'buffer',
		'count',
		'stream',
		'closed'
	],
	#category : 'Zstd-Streams',
	#package : 'Zstd',
	#tag : 'Streams'
}

{ #category : 'instance creation' }
ZstdWriteStream class >> on: aBinaryWriteStream [

	^ self new setTarget: aBinaryWriteStream
]

{ #category : 'accessing' }
ZstdWriteStream >> checksum: aBoolean [

	self checkNotStarted.
	checksum := aBoolean
]

{ #category : 'private' }
ZstdWriteStream >> checkNotStarted [

	stream ifNotNil: [ ^ ZstdError signal: 'the zstd stream started already' ].
	closed ifTrue: [ ^ ZstdError signal: 'the zstd stream is closed' ]
]

{ #category : 'private' }
ZstdWriteStream >> checkOpen [

	closed ifTrue: [ ^ ZstdError signal: 'the zstd stream is closed' ]
]

{ #category : 'actions' }
ZstdWriteStream >> close [
	"End the frame, write the rest of it to the target and free the stream; idempotent"

	closed ifTrue: [ ^ self ].
	self guard: [
		self ensureStream.
		stream submit: buffer from: 1 to: count end: true.
		count := 0.
		[ stream jobs isEmpty ] whileFalse: [ self writeOldest ] ].
	[ stream free ] ensure: [ closed := true ]
]

{ #category : 'private' }
ZstdWriteStream >> ensureStream [

	stream ifNotNil: [ ^ stream ].
	Zstd checkAvailable.
	Zstd checkLevel: level workers: workers.
	stream := ZstdJobStream
		          compressorLevel: level
		          workers: (workers min: Zstd maxWorkers)
		          checksum: checksum
		          pledgedSize: pledgedSize.
	stream registerFinalizer.
	^ stream
]

{ #category : 'private' }
ZstdWriteStream >> guard: aBlock [
	"aBlock; when it unwinds, discard the jobs and free the stream, and I am closed. An unwind before any stream existed (an invalid level or worker count, no plugin) leaves me open: the settings can be corrected"

	^ aBlock ifCurtailed: [
		  stream ifNotNil: [ :each |
			  closed := true.
			  each abandon ] ]
]

{ #category : 'testing' }
ZstdWriteStream >> isClosed [

	^ closed
]

{ #category : 'accessing' }
ZstdWriteStream >> level: anInteger [

	self checkNotStarted.
	level := anInteger
]

{ #category : 'writing' }
ZstdWriteStream >> next: anInteger putAll: aCollection startingAt: start [
	"Write anInteger bytes of aCollection (a ByteArray or a ByteString) from start on"

	| source position stop unit |
	self checkOpen.
	source := Zstd checkBytes: aCollection.
	(start >= 1 and: [ anInteger >= 0 and: [ start + anInteger - 1 <= source size ] ]) ifFalse: [
		^ ZstdError signal: 'a range out of the collection' ].
	unit := ZstdJobStream submitUnit.
	position := start.
	stop := start + anInteger - 1.
	self guard: [
		[ position <= stop ] whileTrue: [
			| n |
			(count = 0 and: [ stop - position + 1 >= unit ])
				ifTrue: [
					"a whole chunk straight from the argument"
					self submit: source from: position to: position + unit - 1.
					position := position + unit ]
				ifFalse: [
					n := unit - count min: stop - position + 1.
					buffer replaceFrom: count + 1 to: count + n with: source startingAt: position.
					count := count + n.
					position := position + n.
					count = unit ifTrue: [
						self submit: buffer from: 1 to: count.
						count := 0 ] ] ] ].
	^ aCollection
]

{ #category : 'writing' }
ZstdWriteStream >> nextPut: aByte [
	"Write one byte (an Integer 0..255, or a Character of code below 256)"

	self checkOpen.
	count = buffer size ifTrue: [
		self guard: [ self submit: buffer from: 1 to: count ].
		count := 0 ].
	count := count + 1.
	buffer at: count put: (aByte isCharacter ifTrue: [ aByte asInteger ] ifFalse: [ aByte ]).
	^ aByte
]

{ #category : 'writing' }
ZstdWriteStream >> nextPutAll: aCollection [
	"Write aCollection (a ByteArray or a ByteString)"

	^ self next: aCollection size putAll: aCollection startingAt: 1
]

{ #category : 'accessing' }
ZstdWriteStream >> pledgedSize: anInteger [
	"The size of everything that will be written (stored in the frame; the stream fails at close when it differs), or -1"

	self checkNotStarted.
	pledgedSize := anInteger
]

{ #category : 'initialization' }
ZstdWriteStream >> setTarget: aBinaryWriteStream [

	target := aBinaryWriteStream.
	level := 3.
	workers := 0.
	checksum := true.
	pledgedSize := -1.
	buffer := ByteArray new: ZstdJobStream submitUnit.
	count := 0.
	closed := false
]

{ #category : 'private' }
ZstdWriteStream >> submit: bytes from: start to: stop [
	"A job on bytes from start to stop; at most two in flight (the oldest's output is written first)"

	self ensureStream.
	[ stream jobs size >= 2 ] whileTrue: [ self writeOldest ].
	stream submit: bytes from: start to: stop end: false
]

{ #category : 'accessing' }
ZstdWriteStream >> target [

	^ target
]

{ #category : 'accessing' }
ZstdWriteStream >> workers: anInteger [

	self checkNotStarted.
	workers := anInteger
]

{ #category : 'private' }
ZstdWriteStream >> writeOldest [
	"Wait for the oldest job, and write everything made so far to the target"

	stream waitOldest.
	stream writeOutputTo: target
]
