"
I hold, on my class side, the 12 primitives of the `ZstdPlugin` of the VM (pharo-vm, `plugins/ZstdPlugin`, protocol 1). `from` and `to` are 1-based and inclusive; sources are a ByteArray or a ByteString, destinations a writable ByteArray, those classes exactly.

- `primInfo`: an Array of 12 slots (protocol, `'ZstdPlugin 1.0'`, zstd's version number, min, max and default level, max workers, held bytes, the budget of held bytes, open streams, the largest synchronous input, the step unit), or nil without the plugin;
- `primCompressBound:`, `primCompress:from:to:level:into:` and `primDecompress:from:to:into:` (synchronous, inputs of at most 256 KiB; they answer the size written, or a negative code), `primContentSize:from:to:` (the size the frames declare, -1 when one does not say, or a negative code);
- `primCompressorNew:workers:checksum:pledgedSize:`, `primDecompressorNew:windowLogMax:` (a stream's handle), `primStreamSubmit:input:from:to:end:key:` (at most 1 MiB, copied: the id of the job of the `AsyncJobsPlugin` that works on it), `primStreamOutputSize:`, `primStreamTake:into:at:` (and `primStreamTake:into:at:count:`, at most that many bytes), `primStreamFree:`;
- `primErrorName:`: the plugin's name of a negative code.

The data's errors are answers (negative codes), not failures. A failure signals: `ZstdUnavailable` without the plugin, `ZstdError` for a bad argument, a read-only destination, a stale stream or one that cannot take more input, no C memory or the plugin's budget of held C memory; a submit beyond the VM's jobs signals what `AsyncJobsPrimitives signalSubmitFailure:in:` signals (`AsyncJobsLimit`, ...).

`isAvailable` asks `primInfo` once per session and keeps it for `staticInfo` (the versions, levels and limits). `missing:during:` makes me behave as if the VM had no plugin while a block runs (the tests).
"
Class {
	#name : 'ZstdPrimitives',
	#superclass : 'Object',
	#classVars : [
		'Available',
		'AvailableSession',
		'Missing',
		'StaticInfo'
	],
	#category : 'Zstd-Primitives',
	#package : 'Zstd',
	#tag : 'Primitives'
}

{ #category : 'failures' }
ZstdPrimitives class >> failed: errorCode in: primitiveName [
	"Signal the error of a failure of the primitive primitiveName"

	| name |
	name := AsyncJobsPrimitives errorNameOf: errorCode.
	(name == #'not found' and: [ self primInfo isNil ]) ifTrue: [ ^ ZstdUnavailable signal ].
	name == #'not found' ifTrue: [ ^ ZstdError signal: primitiveName , ': a stale or unknown stream' ].
	name == #'bad argument' ifTrue: [ ^ ZstdError signal: primitiveName , ': a bad argument' ].
	name == #'no modification' ifTrue: [ ^ ZstdError signal: primitiveName , ': a read-only destination' ].
	name == #'inappropriate operation' ifTrue: [
		"(the tag lets ZstdJobStream tell this refusal from the others)"
		^ ZstdError new
			  tag: name;
			  signal: primitiveName , ': the stream took its last input already, or an earlier job of it failed or was cancelled' ].
	name == #'resource limit exceeded' ifTrue: [ ^ ZstdError signal: primitiveName , ': too many streams' ].
	name == #'insufficient C memory' ifTrue: [
		^ ZstdError signal: primitiveName , ': insufficient C memory, or the budget of the C memory the plugin holds (Zstd info at: #budget)' ].
	name == #'insufficient object memory' ifTrue: [ ^ OutOfMemory signal ].
	^ ZstdError signal: primitiveName , ' failed: ' , name printString
]

{ #category : 'accessing' }
ZstdPrimitives class >> info [
	"The Array of primInfo; signal ZstdUnavailable without the plugin"

	^ self primInfo ifNil: [ ZstdUnavailable signal ]
]

{ #category : 'testing' }
ZstdPrimitives class >> isAvailable [
	"True when the VM has the ZstdPlugin, protocol 1 (asked once per session)"

	Missing == true ifTrue: [ ^ false ].
	AvailableSession == Smalltalk session ifFalse: [
		StaticInfo := self primInfo.
		Available := StaticInfo
			             ifNil: [ false ]
			             ifNotNil: [ :info | info first = 1 ].
		AvailableSession := Smalltalk session ].
	^ Available
]

{ #category : 'accessing' }
ZstdPrimitives class >> staticInfo [
	"The Array of primInfo asked once per session (its counters are those of that moment: the versions, levels and limits are what it is for); signal ZstdUnavailable without the plugin"

	self isAvailable ifFalse: [ ^ ZstdUnavailable signal ].
	^ StaticInfo
]

{ #category : 'testing' }
ZstdPrimitives class >> missing: aBoolean during: aBlock [
	"The value of aBlock while I behave as if the VM had no ZstdPlugin (aBoolean true), for the tests"

	| saved |
	saved := Missing.
	Missing := aBoolean.
	^ aBlock ensure: [ Missing := saved ]
]

{ #category : 'primitives' }
ZstdPrimitives class >> primCompress: source from: start to: stop level: level into: destination [
	"Compress source from start to stop (at most 256 KiB) into one frame at destination's start, with its content size and a checksum: its size, or a negative code (zstd's dstSize_tooSmall when destination is too small)"

	<primitive: 'primitiveCompress' module: 'ZstdPlugin' error: ec>
	^ self failed: ec in: 'primitiveCompress'
]

{ #category : 'primitives' }
ZstdPrimitives class >> primCompressBound: size [
	"The largest compressed size of size bytes"

	<primitive: 'primitiveCompressBound' module: 'ZstdPlugin' error: ec>
	^ self failed: ec in: 'primitiveCompressBound'
]

{ #category : 'primitives' }
ZstdPrimitives class >> primCompressorNew: level workers: workers checksum: aBoolean pledgedSize: size [
	"The handle of a new compressor stream: level, zstd workers (0 .. max workers), a checksum in the frame, the size of the input when known (-1 otherwise)"

	<primitive: 'primitiveCompressorNew' module: 'ZstdPlugin' error: ec>
	^ self failed: ec in: 'primitiveCompressorNew'
]

{ #category : 'primitives' }
ZstdPrimitives class >> primContentSize: source from: start to: stop [
	"The decompressed size that the frames of source from start to stop declare, -1 when one does not say, or a negative code (any size: the plugin reads only the frames' headers; Zstd contentSizeOf: asks it for at most 256 KiB)"

	<primitive: 'primitiveContentSize' module: 'ZstdPlugin' error: ec>
	^ self failed: ec in: 'primitiveContentSize'
]

{ #category : 'primitives' }
ZstdPrimitives class >> primDecompress: source from: start to: stop into: destination [
	"Decompress every frame of source from start to stop (at most 256 KiB) at destination's start, whose size is the cap: the size, or a negative code (-2001 when destination is too small)"

	<primitive: 'primitiveDecompress' module: 'ZstdPlugin' error: ec>
	^ self failed: ec in: 'primitiveDecompress'
]

{ #category : 'primitives' }
ZstdPrimitives class >> primDecompressorNew: maxOutput windowLogMax: windowLog [
	"The handle of a new decompressor stream that answers at most maxOutput bytes; windowLog 0 (27) or 10 .. 27 caps the window a frame may ask for"

	<primitive: 'primitiveDecompressorNew' module: 'ZstdPlugin' error: ec>
	^ self failed: ec in: 'primitiveDecompressorNew'
]

{ #category : 'primitives' }
ZstdPrimitives class >> primErrorName: code [
	"The plugin's name of the negative code"

	<primitive: 'primitiveErrorName' module: 'ZstdPlugin' error: ec>
	^ self failed: ec in: 'primitiveErrorName'
]

{ #category : 'primitives' }
ZstdPrimitives class >> primInfo [
	"The plugin, as an Array of 12 slots; nil when the VM has no ZstdPlugin"

	<primitive: 'primitiveInfo' module: 'ZstdPlugin' error: ec>
	^ nil
]

{ #category : 'primitives' }
ZstdPrimitives class >> primStreamFree: handle [
	"Cancel the jobs of the stream handle and free it (its zstd context in a last job of its lane, on the pool's thread): true; false when the plugin does not know handle (a stream of an earlier load of the plugin, which its shutdown freed: nothing is left to free); ZstdUnavailable without the plugin"

	<primitive: 'primitiveStreamFree' module: 'ZstdPlugin' error: ec>
	((AsyncJobsPrimitives errorNameOf: ec) == #'not found' and: [ self primInfo notNil ]) ifTrue: [ ^ false ].
	^ self failed: ec in: 'primitiveStreamFree'
]

{ #category : 'primitives' }
ZstdPrimitives class >> primStreamOutputSize: handle [
	"The bytes the stream handle made and the image did not take"

	<primitive: 'primitiveStreamOutputSize' module: 'ZstdPlugin' error: ec>
	^ self failed: ec in: 'primitiveStreamOutputSize'
]

{ #category : 'primitives' }
ZstdPrimitives class >> primStreamSubmit: handle input: source from: start to: stop end: aBoolean key: clientKey [
	"Copy source from start to stop (at most 1 MiB) and submit a job of the stream handle that works on it (aBoolean: the stream's last input); answer the job's id, whose record carries clientKey"

	<primitive: 'primitiveStreamSubmit' module: 'ZstdPlugin' error: ec>
	| name |
	name := AsyncJobsPrimitives errorNameOf: ec.
	(#( #'not found' #'bad argument' #'inappropriate operation' #'no modification' #'insufficient C memory' ) includes: name) ifTrue: [
		^ self failed: ec in: 'primitiveStreamSubmit' ].
	^ AsyncJobsPrimitives signalSubmitFailure: ec in: 'primitiveStreamSubmit'
]

{ #category : 'primitives' }
ZstdPrimitives class >> primStreamTake: handle into: destination at: index [
	"Copy (and free) as many bytes the stream handle made as fit into destination from index on: the count"

	<primitive: 'primitiveStreamTake' module: 'ZstdPlugin' error: ec>
	^ self failed: ec in: 'primitiveStreamTake'
]

{ #category : 'primitives' }
ZstdPrimitives class >> primStreamTake: handle into: destination at: index count: anInteger [
	"Copy (and free) at most anInteger of the bytes the stream handle made into destination from index on: the count"

	<primitive: 'primitiveStreamTake' module: 'ZstdPlugin' error: ec>
	^ self failed: ec in: 'primitiveStreamTake'
]
