"
I am the root of the errors of Zstd: `on: ZstdError` catches every one of them.

- `code`: the negative code of the plugin, when the error comes from zstd or from the data (nil for an error of the image's side, such as a bad argument): -1001 .. -1999 are zstd's (-1000 minus its `ZSTD_ErrorCode`: -1020 corrupted data, -1022 a checksum that does not match...), -2001 .. the plugin's (-2001 an output above its cap, which `ZstdLimitExceeded` signals; -2002 the budget of held C memory; -2003 no C memory; -2004 an input that ends inside a frame; -2005 a stream broken by an earlier failure); `messageText` is then the plugin's name of the code (`Zstd errorTextFor:`);
- `isFromEarlierSession`: true for `ZstdStale` (a stream of an earlier session of the image).

`signalCode:` signals the error of a code, of the class `classForCode:` picks.
"
Class {
	#name : 'ZstdError',
	#superclass : 'Error',
	#instVars : [
		'code'
	],
	#category : 'Zstd-Errors',
	#package : 'Zstd',
	#tag : 'Errors'
}

{ #category : 'accessing' }
ZstdError class >> classForCode: anInteger [
	"The class of the error of the plugin's code anInteger"

	anInteger = -2001 ifTrue: [ ^ ZstdLimitExceeded ].
	^ self
]

{ #category : 'signalling' }
ZstdError class >> signalCode: anInteger [
	"Signal the error of the plugin's negative code anInteger, with the plugin's name of it"

	^ (self classForCode: anInteger) new
		  code: anInteger;
		  signal: (Zstd errorTextFor: anInteger)
]

{ #category : 'accessing' }
ZstdError >> code [
	"The plugin's negative code, or nil for an error of the image's side"

	^ code
]

{ #category : 'accessing' }
ZstdError >> code: anInteger [

	code := anInteger
]

{ #category : 'testing' }
ZstdError >> isFromEarlierSession [

	^ false
]
