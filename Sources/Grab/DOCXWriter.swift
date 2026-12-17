import Foundation

enum DOCXWriter {
    static func document(_ text:String) throws -> Data {
        guard text.utf8.count<=32*1024*1024 else { throw ToolkitError.tooLarge }
        let xml=text.split(separator:"\n",omittingEmptySubsequences:false).map { line -> String in
            let clean=String(String.UnicodeScalarView(line.unicodeScalars.filter { $0.value>=32 || [9,10,13].contains($0.value) }))
            let escaped=clean.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;")
            return "<w:p><w:r><w:t xml:space=\"preserve\">\(escaped)</w:t></w:r></w:p>"
        }.joined()
        let document="<?xml version=\"1.0\" encoding=\"UTF-8\"?><w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>\(xml)<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/></w:sectPr></w:body></w:document>"
        let files:[(String,Data)]=[
            ("[Content_Types].xml",Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>".utf8)),
            ("_rels/.rels",Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>".utf8)),
            ("word/document.xml",Data(document.utf8))]
        var output=Data(),central=Data()
        func append(_ value:UInt32,_ count:Int,to data:inout Data) { for index in 0..<count { data.append(UInt8(truncatingIfNeeded:value>>UInt32(index*8))) } }
        let table=(0..<256).map { index -> UInt32 in var value=UInt32(index);for _ in 0..<8 { value=value&1==1 ? 0xedb88320^(value>>1):value>>1 };return value }
        for (name,bytes) in files {
            try Task.checkCancellation();var crc=UInt32.max
            for byte in bytes { crc=table[Int((crc^UInt32(byte))&0xff)]^(crc>>8) };crc ^= UInt32.max
            let offset=UInt32(output.count),filename=Data(name.utf8),size=UInt32(bytes.count)
            for (value,count) in [(UInt32(0x04034b50),4),(20,2),(0x0800,2),(0,2),(0,2),(33,2),(crc,4),(size,4),(size,4),(UInt32(filename.count),2),(0,2)] { append(value,count,to:&output) }
            output.append(filename);output.append(bytes)
            for (value,count) in [(UInt32(0x02014b50),4),(0x0314,2),(20,2),(0x0800,2),(0,2),(0,2),(33,2),(crc,4),(size,4),(size,4),(UInt32(filename.count),2),(0,2),(0,2),(0,2),(0,2),(0x81a40000,4),(offset,4)] { append(value,count,to:&central) };central.append(filename)
        }
        let offset=UInt32(output.count);output.append(central)
        for (value,count) in [(UInt32(0x06054b50),4),(0,2),(0,2),(3,2),(3,2),(UInt32(central.count),4),(offset,4),(0,2)] { append(value,count,to:&output) };return output
    }
}
