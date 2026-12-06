"
I decompress the zstd frames read from a binary read stream (`on:maxSize:`), one after the other, and answer their bytes. The cap is mandatory: past `maxSize` bytes I signal `ZstdLimitExceeded` (a decompression bomb costs no more than the cap).

```
(ZstdReadStream on: aBinaryReadStream maxSize: 100 * 1024 * 1024) upToEnd
```

- `next` (a byte, nil at the end), `next:` (a ByteArray of at most that many bytes, fewer at the end; a large count is read in pieces of at most 4 MiB, so that what is allocated follows what the frames hold, not the count), `readInto:startingAt:count:` (into a ByteArray the reader owns: the count read, fewer at the end; nothing is allocated), `upToEnd`, `atEnd`, `skip:`, `close` (frees the stream; the source is not closed), `isClosed`;
- `windowLogMax:` (before the first read: 10 .. 27, the largest window, 2^n bytes, a frame may ask for; 27 by default).

I read the source 1 MiB at a time; each chunk becomes a job of my stream's lane (at most two in flight), which natively the VM's pool decompresses while the image goes on. The output is taken in pieces of at most 256 KiB into one buffer of mine, allocated once (a stream that allocated a new piece each time would make the image collect its old space every few dozen megabytes). An input that ends inside a frame signals the `ZstdError` -2004 at its end. My stream is freed as soon as its last output was taken; from then on I answer the end in any session of the image. If the reader unwinds or is terminated inside my methods, my jobs are discarded and my stream is freed; a stream dropped without `close` is freed when the image collects it.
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
		'limit',
		'inputEnded',
		'ended',
		'closed'
	],
	#category : 'Zstd-Streams',
	#package : 'Zstd',
	#tag : 'Streams'
}

{ #category : 'accessing' }
ZstdReadStream class >> nextPieceSize [
	"The largest piece next: allocates at once (4 MiB)"

	^ 4 * 1048576
]

{ #category : 'instance creation' }
ZstdReadStream class >> on: aBinaryReadStream maxSize: anInteger [

	Zstd checkMaxSize: anInteger.
	^ self new setSource: aBinaryReadStream maxSize: anInteger
]

{ #category : 'testing' }
ZstdReadStream >> atEnd [
	"True when every byte of the frames was read"

	position < limit ifTrue: [ ^ false ].
	^ self fill not
]

{ #category : 'actions' }
ZstdReadStream >> close [
	"Free the stream (and discard its jobs); idempotent"

	closed ifTrue: [ ^ self ].
	closed := true.
	stream ifNotNil: [ :each | each abandon ].
	buffer := ByteArray new.
	position := limit := 0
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

	(closed or: [ ended ]) ifTrue: [ ^ false ].
	self ensureStream.
	"no return out of the guarded block: ifCurtailed: would take it for an unwind"
	^ self guard: [ self nextOutput ]
]

{ #category : 'private' }
ZstdReadStream >> nextOutput [
	"Make the next piece of output my buffer, feeding and waiting for the jobs as needed: false at the end"

	| count |
	buffer size = 0 ifTrue: [ buffer := ByteArray new: ZstdJobStream takeUnit ].
	[
	(count := stream takeInto: buffer at: 1) > 0 ifTrue: [
		limit := count.
		position := 0.
		^ true ].
	[ inputEnded not and: [ stream jobs size < 2 ] ] whileTrue: [ self feed ].
	stream jobs isEmpty ifTrue: [
		"the end: every job ended and its output was taken"
		stream free.
		ended := true.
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

	position < limit ifFalse: [ self fill ifFalse: [ ^ nil ] ].
	position := position + 1.
	^ buffer at: position
]

{ #category : 'reading' }
ZstdReadStream >> next: anInteger [
	"The next anInteger bytes (fewer at the end), as a ByteArray. A count above nextPieceSize is read in pieces of that size, joined at the end: a huge count on a short stream does not allocate the count"

	| answer count pieces total piece |
	anInteger <= self class nextPieceSize ifTrue: [
		answer := ByteArray new: anInteger.
		count := self readInto: answer startingAt: 1 count: anInteger.
		^ count = anInteger
			  ifTrue: [ answer ]
			  ifFalse: [ answer copyFrom: 1 to: count ] ].
	pieces := OrderedCollection new.
	total := 0.
	[
	piece := ByteArray new: (anInteger - total min: self class nextPieceSize).
	count := self readInto: piece startingAt: 1 count: piece size.
	count > 0 ifTrue: [
		pieces add: (count = piece size
				 ifTrue: [ piece ]
				 ifFalse: [ piece copyFrom: 1 to: count ]).
		total := total + count ].
	count = piece size and: [ total < anInteger ] ] whileTrue.
	pieces size = 1 ifTrue: [ ^ pieces first ].
	answer := ByteArray new: total.
	count := 0.
	pieces do: [ :each |
		answer replaceFrom: count + 1 to: count + each size with: each startingAt: 1.
		count := count + each size ].
	^ answer
]

{ #category : 'reading' }
ZstdReadStream >> readInto: aByteArray startingAt: start count: anInteger [
	"Read the next anInteger bytes (fewer at the end) into aByteArray from start on: the count read"

	| index |
	index := 0.
	[ index < anInteger and: [ position < limit or: [ self fill ] ] ] whileTrue: [
		| n |
		n := anInteger - index min: limit - position.
		aByteArray replaceFrom: start + index to: start + index + n - 1 with: buffer startingAt: position + 1.
		index := index + n.
		position := position + n ].
	^ index
]

{ #category : 'reading' }
ZstdReadStream >> skip: anInteger [
	"Skip the next anInteger bytes (fewer at the end)"

	| left |
	left := anInteger.
	[ left > 0 and: [ position < limit or: [ self fill ] ] ] whileTrue: [
		| n |
		n := left min: limit - position.
		position := position + n.
		left := left - n ]
]

{ #category : 'initialization' }
ZstdReadStream >> setSource: aBinaryReadStream maxSize: anInteger [

	source := aBinaryReadStream.
	maxSize := anInteger.
	windowLogMax := 0.
	buffer := ByteArray new.
	position := limit := 0.
	inputEnded := false.
	ended := false.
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
	rest := buffer copyFrom: position + 1 to: limit.
	position := limit := 0.
	(closed or: [ ended ]) ifTrue: [ ^ rest ].
	self ensureStream.
	answer := self guard: [ self drainPrefixedBy: rest ].
	stream free.
	ended := true.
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
