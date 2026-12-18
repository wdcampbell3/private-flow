package dev.privateflow

/** Pure, phone-local insertion policy. Null context means preserve original case. */
internal object InsertionFormatting {
    fun beforeSelection(text:String, selectionStart:Int, selectionEnd:Int, offset:Int):String? {
        if(selectionStart !in 0..text.length || selectionEnd !in 0..text.length)return null
        val before=text.substring(0,minOf(selectionStart,selectionEnd))
        // An empty/whitespace-only truncated window cannot establish field start.
        if(offset!=0 && before.all { it.isWhitespace() } && before.none(::paragraphBreak))return null
        return before
    }

    fun afterSelection(text:String, selectionStart:Int, selectionEnd:Int):String? {
        if(selectionStart !in 0..text.length || selectionEnd !in 0..text.length)return null
        return text.substring(maxOf(selectionStart,selectionEnd))
    }

    fun format(transcript:String, before:String?, after:String?=null):String {
        if(transcript.isBlank())return ""
        // Normalize only literal trailing spaces, retaining punctuation/newlines.
        var result=transcript.trimEnd(' ')
        if(before!=null && midSentence(before)) {
            var index=0
            while(index<result.length) {
                val codePoint=result.codePointAt(index)
                val count=Character.charCount(codePoint)
                if(Character.isLetter(codePoint)) {
                    result=result.substring(0,index)+result.substring(index,index+count).lowercase()+result.substring(index+count)
                    break
                }
                index+=count
            }
        }
        // The model ends every recording with a period. When the sentence carries on
        // after the cursor it doesn't belong; abbreviations like "U.S." keep theirs.
        if(after!=null && continuesSentence(after) && finalPeriod.containsMatchIn(result))result=result.dropLast(1)
        // A space before the text when it would run into a word.
        val last=before?.lastOrNull()
        if(last!=null && !last.isWhitespace() && last !in OPENERS && result.first() !in CLOSERS)result=" "+result
        // A space after it, unless a space or punctuation already follows.
        val next=after?.firstOrNull()
        if(next!=null && (next.isWhitespace() || next in CLOSERS))return result
        return result+" "
    }

    private const val OPENERS="([{\"'“‘«‹/"
    private const val CLOSERS=",.;:!?)]}”’»›"
    private val finalPeriod=Regex("(?:^|\\s)[^\\s.]+\\.$")

    /** Whether the text after the cursor goes on with the same sentence: something on the
     *  same line that doesn't start with a capitalised word ("I" aside). */
    private fun continuesSentence(after:String):Boolean {
        val rest=after.trimStart(' ','\t')
        if(rest.isEmpty() || paragraphBreak(rest[0]))return false
        val word=Regex("^[\\p{L}'’]+").find(rest)?.value ?: return true
        val capitalised=word[0].isUpperCase() && word.drop(1).none { it.isUpperCase() }
        return !capitalised || word=="I" || word.startsWith("I'") || word.startsWith("I’")
    }

    private fun midSentence(before:String):Boolean {
        for(c in before.reversed()) {
            if(paragraphBreak(c))return false
            // Quotes/brackets do not hide sentence punctuation or paragraph/field start.
            if(c.isWhitespace() || c in "\"'“”‘’«»‹›()[]{}")continue
            return c!='.' && c!='!' && c!='?'
        }
        return false
    }

    private fun paragraphBreak(c:Char)=c=='\n' || c=='\r' || c=='\u2028' || c=='\u2029'
}
