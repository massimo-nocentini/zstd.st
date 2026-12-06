"
I am signalled when a decompression would answer more bytes than its cap (`maxSize:`): the plugin's code -2001. The decompression stops at the cap (after at most one byte more), so a small input that expands to gigabytes (a decompression bomb) costs no more than the cap.
"
Class {
	#name : 'ZstdLimitExceeded',
	#superclass : 'ZstdError',
	#category : 'Zstd-Errors',
	#package : 'Zstd',
	#tag : 'Errors'
}
