"
I decompress the zstd frames read from a binary read stream (`on:maxSize:`), one after the other, and answer their bytes. The cap is mandatory: past `maxSize` bytes I signal `ZstdLimitExceeded` (a decompression bomb costs no more than the cap).

```
(ZstdReadStream on: aBinaryReadStream maxSize: 100 * 1024 * 1024) upToEnd
```

- `next` (a byte, nil at the end), `next:` (a ByteArray of at most that many bytes, fewer at the end), `upToEnd`, `atEnd`, `skip:`, `close` (frees the stream; the source is not closed), `isClosed`;
- `windowLogMax:` (before the first read: 10 .. 27, the largest window, 2^n bytes, a frame may ask for; 27 by default).

I read the source 1 MiB at a time; each chunk becomes a job of my stream's lane (at most two in flight), which natively the VM's pool decompresses while the image goes on. The output is taken in pieces of at most 256 KiB. An input that ends inside a frame signals the `ZstdError` -2004 at its end. My stream is freed as soon as its last output was taken. If the reader unwinds or is terminated inside my methods, my jobs are discarded and my stream is freed; a stream dropped without `close` is freed when the image collects it.
"
Class {
	#name : 'ZstdReadStream',
	#superclass : 'Object',
	#instVars : [
		'source',
		'maxSize',
		'windowLogMax',
		'stream',
		'buffer',
		'position',
		'inputEnded',
		'closed'
	],
	#category : 'Zstd-Streams',
	#package : 'Zstd',
	#tag : 'Streams'
}

{ #category : 'instance creation' }
ZstdReadStream class >> on: aBinaryReadStream maxSize: anInteger [

	Zstd checkMaxSize: anInteger.
	^ self new setSource: aBinaryReadStream maxSize: anInteger
]

{ #category : 'testing' }
ZstdReadStream >> atEnd [
	"True when every byte of the frames was read"

	position < buffer size ifTrue: [ ^ false ].
	^ self fill not
]

{ #category : 'actions' }
ZstdReadStream >> close [
	"Free the stream (and discard its jobs); idempotent"

	closed ifTrue: [ ^ self ].
	closed := true.
	stream ifNotNil: [ :each | each abandon ].
	buffer := ByteArray new.
	position := 0
]

{ #category : 'private' }
ZstdReadStream >> drainPrefixedBy: aByteArray [
	"Feed the rest of the source and wait for every job; answer aByteArray followed by all the output"

	[ inputEnded ] whileFalse: [
		stream jobs size >= 2 ifTrue: [
			stream waitOldest.
			stream spillIfLarge ].
		self feed ].
	[ stream jobs isEmpty ] whileFalse: [
		stream waitOldest.
		stream spillIfLarge ].
	^ stream contentsPrefixedBy: aByteArray
]

{ #category : 'private' }
ZstdReadStream >> ensureStream [

	stream ifNotNil: [ ^ stream ].
	closed ifTrue: [ ^ ZstdError signal: 'the zstd stream is closed' ].
	Zstd checkAvailable.
	stream := ZstdJobStream decompressorMaxSize: maxSize windowLogMax: windowLogMax.
	stream registerFinalizer.
	^ stream
]

{ #category : 'private' }
ZstdReadStream >> feed [
	"Submit the next chunk of the source (the last one when the source is at its end)"

	| chunk |
	chunk := source next: ZstdJobStream submitUnit.
	chunk class == ByteArray ifFalse: [ chunk := chunk asByteArray ].
	inputEnded := source atEnd.
	stream submit: chunk from: 1 to: chunk size end: inputEnded
]

{ #category : 'private' }
ZstdReadStream >> fill [
	"Make the next piece of output my buffer: false at the end"

	closed ifTrue: [ ^ false ].
	self ensureStream.
	"no return out of the guarded block: ifCurtailed: would take it for an unwind"
	^ self guard: [ self nextOutput ]
]

{ #category : 'private' }
ZstdReadStream >> nextOutput [
	"Make the next piece of output my buffer, feeding and waiting for the jobs as needed: false at the end"

	| chunk |
	[
	(chunk := stream takeChunk) ifNotNil: [
		buffer := chunk.
		position := 0.
		^ true ].
	[ inputEnded not and: [ stream jobs size < 2 ] ] whileTrue: [ self feed ].
	stream jobs isEmpty ifTrue: [
		"the end: every job ended and its output was taken"
		stream free.
		^ false ].
	stream waitOldest ] repeat
]

{ #category : 'private' }
ZstdReadStream >> guard: aBlock [
	"aBlock; when it unwinds, discard the jobs and free the stream"

	^ aBlock ifCurtailed: [
		  closed := true.
		  stream ifNotNil: [ :each | each abandon ] ]
]

{ #category : 'testing' }
ZstdReadStream >> isClosed [

	^ closed
]

{ #category : 'accessing' }
ZstdReadStream >> maxSize [

	^ maxSize
]

{ #category : 'reading' }
ZstdReadStream >> next [
	"The next byte, or nil at the end"

	position < buffer size ifFalse: [ self fill ifFalse: [ ^ nil ] ].
	position := position + 1.
	^ buffer at: position
]

{ #category : 'reading' }
ZstdReadStream >> next: anInteger [
	"The next anInteger bytes (fewer at the end), as a ByteArray"

	| answer index |
	answer := ByteArray new: anInteger.
	index := 0.
	[ index < anInteger and: [ position < buffer size or: [ self fill ] ] ] whileTrue: [
		| n |
		n := anInteger - index min: buffer size - position.
		answer replaceFrom: index + 1 to: index + n with: buffer startingAt: position + 1.
		index := index + n.
		position := position + n ].
	^ index = anInteger
		  ifTrue: [ answer ]
		  ifFalse: [ answer copyFrom: 1 to: index ]
]

{ #category : 'reading' }
ZstdReadStream >> skip: anInteger [
	"Skip the next anInteger bytes (fewer at the end)"

	| left |
	left := anInteger.
	[ left > 0 and: [ position < buffer size or: [ self fill ] ] ] whileTrue: [
		| n |
		n := left min: buffer size - position.
		position := position + n.
		left := left - n ]
]

{ #category : 'initialization' }
ZstdReadStream >> setSource: aBinaryReadStream maxSize: anInteger [

	source := aBinaryReadStream.
	maxSize := anInteger.
	windowLogMax := 0.
	buffer := ByteArray new.
	position := 0.
	inputEnded := false.
	closed := false
]

{ #category : 'accessing' }
ZstdReadStream >> source [

	^ source
]

{ #category : 'reading' }
ZstdReadStream >> upToEnd [
	"Every byte left, as one ByteArray: the rest of the input is fed to the jobs and their output answered at the end, allocated once (as Zstd decompress:maxSize: does)"

	| rest answer |
	rest := buffer copyFrom: position + 1 to: buffer size.
	buffer := ByteArray new.
	position := 0.
	closed ifTrue: [ ^ rest ].
	self ensureStream.
	answer := self guard: [ self drainPrefixedBy: rest ].
	stream free.
	^ answer
]

{ #category : 'accessing' }
ZstdReadStream >> windowLogMax: anInteger [
	"The largest window, 2^anInteger bytes (10 .. 27), a frame may ask for; before the first read"

	stream ifNotNil: [ ^ ZstdError signal: 'the zstd stream started already' ].
	(anInteger isInteger and: [ anInteger between: 10 and: 27 ]) ifFalse: [
		^ ZstdError signal: 'the window log is 10 to 27, not ' , anInteger printString ].
	windowLogMax := anInteger
]
