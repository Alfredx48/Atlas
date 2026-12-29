import Foundation

// A small stand-in for Core. It checks request shapes and vectors but never sees text.
final class PretendCore {
    var notebook:String?,proof="",epoch=NoteCode.id(8),seq=0,day=0
    var members=[String:(member:String,ack:Int)]()
    var notes=[String:(seq:Int,heads:[[String:Any]])]()
    var blobs=[String:Data](),retained=[String:[[String:Any]]]()
    var uploads=[String:(note:String,head:[String:Any],data:Data)]()
    private struct Refusal:Error { let code:String }

    func handle(_ device:String,_ body:Data) throws -> Data {
        precondition(body.count <= 3950,"Request leaves no room for the encrypted frame")
        let text=String(decoding:body,as:UTF8.self)
        precondition(!text.contains(":null"))
        let data=try JSONSerialization.jsonObject(with:body) as! [String:Any]
        var reply:[String:Any]
        do { reply=try perform(device,data);reply["ok"]=true;reply["message"]="Done" }
        catch let refusal as Refusal { reply=["ok":false,"error":refusal.code,"message":"Refused: "+refusal.code] }
        reply["version"]=1
        return try JSONSerialization.data(withJSONObject:reply)
    }
    private func order(_ a:[String:Any],_ b:[String:Any]) -> NoteCode.Order { NoteCode.compare(a["vector"] as! [String:Int],b["vector"] as! [String:Int]) }
    private func item(_ note:String) -> [String:Any] { ["note":note,"seq":notes[note]!.seq,"heads":notes[note]!.heads.map { $0.filter { $0.key != "day" } }] }
    private func status(_ device:String) -> [String:Any] {
        var result:[String:Any]=["role":"admin","joined":members[device] != nil,"seq":seq,"count":notes.count,"used":0,"limit":1,"devices":[]]
        if let notebook { result["notebook"]=notebook;result["epoch"]=epoch }
        if let mine=members[device] { result["member"]=mine.member }
        return result
    }
    private func perform(_ device:String,_ data:[String:Any]) throws -> [String:Any] {
        let fields:[String:Set<String>]=["status":[],"join":["notebook","proof","create","backup"],"leave":["notebook"],"reset":["confirm"],
            "list":["notebook","epoch","after"],"get":["notebook","note","version","offset"],"deleted":["notebook","after"],"begin":["notebook","note","head"],"chunk":["notebook","version","index","data"]]
        let op=data["op"] as! String
        guard Set(data.keys) == fields[op]!.union(["op"]) else { throw Refusal(code:"invalid") }
        if op == "status" { return status(device) }
        if op == "reset" { notebook=nil;members=[:];notes=[:];blobs=[:];retained=[:];uploads=[:];seq=0;return status(device) }
        let wanted=data["notebook"] as! String
        if op == "join" {
            if notebook == nil {
                guard data["create"] as! Bool else { throw Refusal(code:"missing") }
                notebook=wanted;proof=data["proof"] as! String;epoch=NoteCode.id(8)
            }
            guard notebook == wanted,proof == data["proof"] as! String else { throw Refusal(code:"proof") }
            if members[device] == nil { members[device]=(NoteCode.id(8),0) }
            return status(device)
        }
        guard let notebook else { throw Refusal(code:"missing") }
        guard notebook == wanted else { throw Refusal(code:"notebook") }
        if op == "leave" { members[device]=nil;return status(device) }
        guard let mine=members[device] else { throw Refusal(code:"notJoined") }
        switch op {
        case "list":
            let after=data["after"] as! Int
            guard data["epoch"] as! String == epoch,after <= seq,after == 0 || after >= mine.ack else { throw Refusal(code:"resync") }
            members[device]!.ack=after
            let changed=notes.filter { $0.value.seq > after }.sorted { $0.value.seq < $1.value.seq }.map(\.key)
            let page=changed.prefix(3)
            return ["items":page.map(item),"cursor":changed.count > 3 ? notes[page.last!]!.seq : seq,"more":changed.count > 3]
        case "deleted":
            let after=data["after"] as! String,left=retained.keys.filter { $0 > after }.sorted()
            let page=left.prefix(1).map { id in ["note":id,"versions":retained[id]!.map { $0.filter { $0.key != "day" } }] as [String:Any] }
            return ["items":page,"after":left.first ?? after,"more":left.count > 1]
        case "get":
            guard let blob=blobs[data["version"] as! String] else { throw Refusal(code:"missing") }
            let offset=data["offset"] as! Int
            return ["offset":offset,"size":blob.count,"data":NoteCode.encode(blob.subdata(in:offset..<min(blob.count,offset+32768)))]
        case "begin":
            let head=data["head"] as! [String:Any],note=data["note"] as! String
            precondition(Set(head.keys) == ["version","author","kind","vector","size","hash","seal"])
            if try plan(note,head) { return ["next":0,"done":true,"item":item(note)] }
            if uploads[device]?.head["version"] as? String != head["version"] as? String { uploads[device]=(note,head,Data()) }
            return ["next":uploads[device]!.data.count/2560,"done":false]
        default:
            guard var upload=uploads[device],upload.head["version"] as! String == data["version"] as! String else { throw Refusal(code:"missing") }
            let index=data["index"] as! Int,size=upload.head["size"] as! Int
            if index == upload.data.count/2560-1 { return ["next":index+1,"done":false] }
            guard index*2560 == upload.data.count,let part=NoteCode.decode(data["data"] as! String),part.count == min(2560,size-index*2560) else { throw Refusal(code:"invalid") }
            upload.data.append(part);uploads[device]=upload
            if upload.data.count < size { return ["next":index+1,"done":false] }
            uploads[device]=nil
            _=try plan(upload.note,upload.head)
            var head=upload.head
            head["erased"]=false;head["day"]=day
            blobs[head["version"] as! String]=upload.data
            for old in notes[upload.note]?.heads ?? [] where order(head,old) == .after && old["kind"] as! String == "delete" && !(old["erased"] as! Bool) { retained[upload.note,default:[]].append(old) }
            seq += 1
            notes[upload.note]=(seq,(notes[upload.note]?.heads ?? []).filter { order(head,$0) != .after }+[head])
            return ["next":index+1,"done":true,"item":item(upload.note)]
        }
    }
    private func plan(_ note:String,_ head:[String:Any]) throws -> Bool {
        let heads=notes[note]?.heads ?? []
        if heads.contains(where:{ $0["version"] as! String == head["version"] as! String }) { return true }
        if heads.contains(where:{ order(head,$0) == .before }) { throw Refusal(code:"superseded") }
        if heads.filter({ order(head,$0) != .after }).count >= 8 { throw Refusal(code:"heads") }
        return false
    }
    func advance(_ days:Int) {
        day += days
        for (note,old) in retained {
            for head in old where day-(head["day"] as! Int) >= 30 { blobs[head["version"] as! String]=nil }
            let left=old.filter { day-($0["day"] as! Int) < 30 }
            retained[note]=left.isEmpty ? nil : left
        }
        for (note,record) in notes where record.heads.contains(where:{ $0["kind"] as! String == "delete" && day-($0["day"] as! Int) >= 30 }) {
            seq += 1
            notes[note]=(seq,record.heads.map { old in
                var head=old
                if old["kind"] as! String == "delete" { head["erased"]=true;blobs[old["version"] as! String]=nil }
                return head
            })
        }
    }
    func lose(_ note:String) { notes[note]=nil;epoch=NoteCode.id(8);uploads=[:] }
}

final class PretendShelf: NoteShelf {
    struct Copy { let text:String;let day:Int }
    var live=[String:String](),chats=Set<String>(),copies=[String:[Copy]](),opened=Set<String>(),day=0
    var trash:[String:String] { copies.compactMapValues { $0.last?.text } }
    func ids() -> [String] { Array(live.keys) }
    func note(_ id:String) -> ShelfNote { live[id].map { .text($0,updated:1,local:chats.contains(id)) } ?? .missing }
    func archived(_ id:String) -> String? { trash[id] }
    func write(_ id:String,text:String,updated:Int,expected:String?) -> Bool {
        guard !opened.contains(id),NoteCode.same(live[id],expected) else { return false }
        live[id]=text
        return true
    }
    func remove(_ id:String,expected:String) -> Bool {
        guard !opened.contains(id),NoteCode.same(live[id],expected) else { return false }
        delete(id)
        return true
    }
    func delete(_ id:String) { copies[id,default:[]].append(Copy(text:live.removeValue(forKey:id)!,day:day)) }
    func restore(_ id:String) { live[id]=copies[id]!.removeLast().text }
    func trashed() -> [String:String] { trash }
    func expire(keeping:Set<String>) {
        for (id,list) in copies {
            let left=list.indices.filter { day-list[$0].day < 30 || (keeping.contains(id) && $0 == list.count-1) }.map { list[$0] }
            copies[id]=left.isEmpty ? nil : left
        }
    }
    func discard(_ texts:[String]) {
        for text in texts where !live.values.contains(text) && !copies.values.contains(where:{ $0.contains { $0.text == text } }) {
            copies[NoteCode.id(16)]=[Copy(text:text,day:day)]
        }
    }
    func add(_ text:String) { if !live.values.contains(text) { live[NoteCode.id(16)]=text } }
}

struct NoteSimulation {
    var send:(String,Data) async throws -> Data
    var advance:(Int) async throws -> Void
    var lose:(String) async throws -> Void
    static func pretend() -> NoteSimulation {
        let core=PretendCore()
        return .init(send:{ try core.handle($0,$1) },advance:{ core.advance($0) },lose:{ core.lose($0) })
    }
}

private struct Cut:Error {}
private final class Phone {
    let id=NoteCode.id(8),shelf:PretendShelf,folder:URL,core:NoteSimulation
    var sync:NoteSync!
    var cut:((String,Bool) -> Bool)?      // op, after Core handled it
    var change:((inout [String:Any]) -> Void)?
    var requests=[String]()
    init(_ core:NoteSimulation,_ root:URL,shelf:PretendShelf = .init()) {
        self.core=core;self.shelf=shelf;folder=root.appendingPathComponent(id)
        open()
    }
    func open() {
        sync=NoteSync(folder:folder,shelf:shelf,device:"Phone "+id) { [unowned self] request in
            requests.append(request.op)
            let body=try JSONEncoder().encode(request)
            if cut?(request.op,false) == true { throw Cut() }
            var reply=try await core.send(id,body)
            if cut?(request.op,true) == true { throw Cut() }
            if let change {
                var fields=try JSONSerialization.jsonObject(with:reply) as! [String:Any]
                change(&fields)
                reply=try JSONSerialization.data(withJSONObject:fields)
            }
            return try JSONDecoder().decode(NoteSyncReply.self,from:reply)
        }
    }
    var cursor:Int { get throws { try JSONDecoder().decode(NoteSync.State.self,from:Data(contentsOf:folder.appendingPathComponent("state.json"))).cursor } }
    var author:String { get throws { try JSONDecoder().decode(NoteSync.State.self,from:Data(contentsOf:folder.appendingPathComponent("state.json"))).author } }
}
private func fails(_ expected:NoteSyncProblem?=nil,_ work:() async throws -> Void) async {
    do { try await work() }
    catch { precondition(expected == nil || error as? NoteSyncProblem == expected,"\(error)");return }
    preconditionFailure("Should have failed")
}

func testNoteFixtures(_ path:String="Tests/notes-fixtures.json") throws {
    struct Fixtures:Decodable {
        struct Case:Decodable { let name,note:String;let head:NoteHead;let binding,nonce,plaintext:String?;let data:String;let payload:NotePayload? }
        struct Pair:Decodable { let a,b:[String:Int];let result:String }
        let secret,keyText,notebook,proof:String
        let cases,mustFail:[Case]
        let compare:[Pair]
    }
    let all=try JSONDecoder().decode(Fixtures.self,from:Data(contentsOf:URL(fileURLWithPath:path)))
    let keys=try NoteKeys(secret:NoteCode.bytes(all.secret)!)
    precondition(keys.notebook == all.notebook && keys.proof == all.proof && keys.text == all.keyText)
    precondition(try! NoteKeys(text:" "+all.keyText.lowercased().replacingOccurrences(of:"-",with:" ")).secret == keys.secret)
    precondition((try? NoteKeys(text:all.keyText.replacingOccurrences(of:"63BC",with:"63BD"))) == nil)
    precondition((try? NoteKeys(text:"é"+all.keyText)) == nil)
    for item in all.cases {
        let data=NoteCode.decode(item.data)!
        precondition(NoteCode.encode(data) == item.data && keys.binding(item.note,item.head) == item.binding,item.name)
        let payload=try keys.open(item.note,item.head,data)
        precondition(payload == item.payload,item.name)
        let (head,sealed)=try keys.seal(item.note,version:item.head.version,author:item.head.author,kind:item.head.kind,vector:item.head.vector,
                                        plaintext:NoteCode.decode(item.plaintext!)!,nonce:NoteCode.bytes(item.nonce!)!)
        precondition(head == item.head && sealed == data,item.name)
        let own=try NoteKeys.plaintext(payload)
        precondition(own.count%512 == 0)
        precondition(try! JSONDecoder().decode(NotePayload.self,from:own) == payload)
    }
    for item in all.mustFail { precondition((try? keys.open(item.note,item.head,NoteCode.decode(item.data)!)) == nil,item.name) }
    var erased=all.cases[2].head
    erased.erased=true
    precondition(keys.verify(all.cases[2].note,erased))
    var edit=all.cases[0].head
    edit.erased=true
    precondition(!keys.verify(all.cases[0].note,edit),"Only a deletion can be erased")
    for pair in all.compare { precondition("\(NoteCode.compare(pair.a,pair.b))" == pair.result) }
    let id=UUID()
    precondition(NoteCode.uuid(NoteCode.note(id)) == id && NoteCode.uuid("x") == nil)
    precondition(!NoteCode.same("\u{e9}","e\u{301}"))
    print("Notebook key, sealing and shared fixture checks passed")
}

func testNoteSyncing(_ make:() async throws -> NoteSimulation) async throws {
    let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    let core=try await make(),keys=try NoteKeys(secret:NoteCode.random(32))
    let a=Phone(core,root),b=Phone(core,root)
    let shared=NoteCode.id(16),differs=NoteCode.id(16),chat=NoteCode.id(16),voice=NoteCode.id(16)
    func both(_ rounds:Int=2) async throws { for _ in 0..<rounds { _=try await a.sync.sync(keys);_=try await b.sync.sync(keys) } }
    func agree(_ line:UInt=#line) { precondition(a.shelf.live.filter { !a.shelf.chats.contains($0.key) && !$0.value.isEmpty } == b.shelf.live,"\(a.shelf.live) \(b.shelf.live)",line:line) }

    // Nothing is sent until a verified backup exists.
    await fails { try await a.sync.start(keys,create:true) { throw Cut() } }
    precondition(a.requests.isEmpty && !NoteSync.active(a.folder))
    await fails { try await b.sync.start(keys,create:false) {} }
    a.shelf.live=[shared:"Same",differs:"From A",chat:"Private exchange",voice:""]
    a.shelf.chats=[chat]
    b.shelf.live=[shared:"Same",differs:"From B"]
    a.cut={ $0 == "join" && $1 }
    await fails { try await a.sync.start(keys,create:true) {} }
    a.cut=nil
    try await a.sync.start(keys,create:true) {}
    try await b.sync.start(keys,create:false) {}
    try await both()
    precondition(b.shelf.live[chat] == nil && b.shelf.live[voice] == nil && b.shelf.live[shared] == "Same")
    precondition(!NoteSync.holds(chat,in:a.folder) && NoteSync.holds(shared,in:a.folder))
    // First sync never overwrites. Both phones keep their own text until someone picks.
    precondition(a.shelf.live[differs] == "From A" && b.shelf.live[differs] == "From B")
    for phone in [a,b] {
        let list=try await phone.sync.conflicts()
        precondition(list.map(\.id) == [differs] && Set(list[0].edits.compactMap { $0.payload?.text }) == ["From A","From B"])
    }
    let first=try await a.sync.conflicts()[0]
    try await a.sync.resolve(first,text:"From A",keys)
    await fails(.changed) { try await a.sync.resolve(first,text:"From A",keys) }
    try await both()
    agree()
    let kept=try await b.sync.others()[differs] ?? [],none=try await b.sync.conflicts()
    precondition(kept.map(\.text) == ["From B"] && none.isEmpty)
    print("First sync, chat exclusion and conflict choice passed")

    // Ordinary edits, long notes and an edit made offline.
    let long=String(repeating:"Long line é🥛\n",count:9000)
    a.shelf.live[shared]=long
    try await both()
    precondition(NoteCode.same(b.shelf.live[shared],long))
    a.shelf.live[shared]=String(repeating:"x",count:262144)
    let problems=try await a.sync.sync(keys)
    precondition(problems[shared] != nil && NoteCode.same(b.shelf.live[shared],long))
    a.shelf.live[shared]="Edited"
    try await both()
    agree()
    // An open note isn't replaced under someone's hands.
    b.shelf.opened=[shared]
    a.shelf.live[shared]="Newer from A"
    try await both()
    precondition(b.shelf.live[shared] == "Edited")
    b.shelf.live[shared]="Typed on B"
    b.shelf.opened=[]
    try await both()
    let clash=try await b.sync.conflicts()
    precondition(clash.count == 1 && clash[0].edits.count == 2 && b.shelf.live[shared] == "Typed on B" && a.shelf.live[shared] == "Newer from A")
    // Choosing works offline, even with newer typing not sent yet.
    a.cut={ _,_ in true }
    a.shelf.live[shared]="Offline typing"
    await fails { _=try await a.sync.sync(keys) }
    await fails(.changed) { try await a.sync.resolve(clash[0],text:"Combined",keys) }
    let fresh=try await a.sync.conflicts()[0]
    precondition(fresh.edits.contains { $0.payload?.text == "Offline typing" })
    try await a.sync.resolve(fresh,text:"Combined",separate:true,keys)
    precondition(a.shelf.live[shared] == "Combined" && a.shelf.live.values.contains("Typed on B"))
    a.open();a.cut=nil // Relaunch with everything still waiting.
    try await both()
    agree()
    print("Edits, open notes, size limit and offline choice passed")

    // Deletion moves to Recently Deleted, comes back as an edit, and never beats an edit.
    a.shelf.delete(shared)
    try await both()
    precondition(b.shelf.live[shared] == nil && b.shelf.trash[shared] == "Combined")
    b.shelf.restore(shared)
    try await both()
    agree()
    precondition(a.shelf.live[shared] == "Combined")
    // The replaced deletion can still be read, apart from the note.
    let earlier=try await b.sync.replaced(keys)
    precondition(earlier?.compactMap { $0.payload?.text } == ["Combined"])
    b.change={ if $0["data"] != nil { $0["data"]="AAAA" } }
    await fails(.unverified) { _=try await b.sync.replaced(keys) }
    b.change={ fields in if fields["after"] is String { fields["ok"]=false;fields["error"]="invalid" } }
    let absent=try await b.sync.replaced(keys)
    precondition(absent == nil)
    b.change=nil
    a.shelf.delete(shared);b.shelf.live[shared]="Still needed"
    try await both()
    for phone in [a,b] {
        let list=try await phone.sync.conflicts()
        precondition(phone.shelf.live[shared] == "Still needed" && list.count == 1 && list[0].deleted)
    }
    let undecided=try await b.sync.conflicts()[0]
    try await b.sync.resolve(undecided,text:"Still needed",delete:true,keys)
    try await both()
    precondition(a.shelf.live[shared] == nil && b.shelf.live[shared] == nil && b.shelf.trash[shared] != nil)
    // A missing file that nobody deleted is written again.
    let carried=try await a.sync.others()[shared] ?? []
    precondition(carried.map(\.text) == ["Combined"])
    a.shelf.live[differs]=nil
    try await both()
    precondition(a.shelf.live[differs] == "From A")
    try await core.advance(31)
    a.shelf.day += 31;b.shelf.day += 31
    try await both(3)
    precondition(a.shelf.trash[shared] == nil && b.shelf.trash[shared] == nil)
    agree()
    let expired=try await a.sync.replaced(keys)
    precondition(expired?.isEmpty == true)
    // Deleting before typing syncs sends that typing, and what the note already carried.
    let brief=NoteCode.id(16)
    a.shelf.live[brief]="First"
    try await both()
    a.shelf.live[brief]="Never synced";a.shelf.delete(brief)
    try await both()
    let last=try await b.sync.others()[brief] ?? []
    precondition(b.shelf.live[brief] == nil && last.map(\.text) == ["First"])
    print("Deletion, restore, edit after deletion and erasing passed")

    // Damaged or forged replies change nothing and keep the place in the list.
    a.shelf.live[differs]="Tampered with"
    _=try await a.sync.sync(keys)
    let before=try b.cursor
    b.change={ fields in
        if let data=fields["data"] as? String { fields["data"]=(data.first == "A" ? "B" : "A")+data.dropFirst() }
    }
    await fails(.unverified) { _=try await b.sync.sync(keys) }
    b.change={ fields in
        guard var items=fields["items"] as? [[String:Any]],!items.isEmpty,var heads=items[0]["heads"] as? [[String:Any]] else { return }
        heads[0]["kind"]="delete";heads[0]["erased"]=true
        items[0]["heads"]=heads;fields["items"]=items
    }
    await fails(.unverified) { _=try await b.sync.sync(keys) }
    let still=try b.cursor
    precondition(still == before && b.shelf.live[differs] == "From A")
    b.change=nil
    try await both()
    precondition(b.shelf.live[differs] == "Tampered with")

    // Core lost a note nobody touched. A phone that joins later still gets it.
    try await core.lose(differs)
    try await both()
    let late=Phone(core,root)
    try await late.sync.start(keys,create:false) {}
    _=try await late.sync.sync(keys)
    precondition(late.shelf.live[differs] == "Tampered with")
    // Core lost a note: phones send it back. Unsent edits also survive.
    try await core.lose(differs)
    b.shelf.live[differs]="Edited while lost"
    try await both(3)
    agree()
    precondition(a.shelf.live[differs] == "Edited while lost")
    let calm=try await a.sync.conflicts()
    precondition(calm.isEmpty)

    // An older copy of this phone's data takes a new author, so counts never repeat.
    let copy=root.appendingPathComponent("copy"),old=a.shelf.live
    try FileManager.default.copyItem(at:a.folder,to:copy)
    let author=try a.author
    a.shelf.live[differs]="After the copy"
    try await both()
    try FileManager.default.removeItem(at:a.folder)
    try FileManager.default.moveItem(at:copy,to:a.folder)
    a.shelf.live=old;a.open()
    a.shelf.live[differs]="Typed on the old copy"
    try await both()
    let renewed=try a.author
    precondition(renewed != author)
    let split=try await b.sync.conflicts()
    precondition(split.count == 1 && Set(split[0].edits.compactMap { $0.payload?.text }) == ["After the copy","Typed on the old copy"])
    // If Core drops one of two versions, the phone keeps it and sends it back.
    let mine=b.shelf.live[differs]!
    b.shelf.live[differs]="Typed again"
    a.change={ fields in
        guard var items=fields["items"] as? [[String:Any]] else { return }
        for index in items.indices where items[index]["note"] as? String == differs {
            let heads=(items[index]["heads"] as! [[String:Any]]).sorted { ($0["vector"] as! [String:Int]).values.reduce(0,+) > ($1["vector"] as! [String:Int]).values.reduce(0,+) }
            items[index]["heads"]=[heads[0]]
        }
        fields["items"]=items
    }
    _=try await b.sync.sync(keys)
    let both0=try await a.sync.conflicts()[0].edits.count
    _=try await a.sync.sync(keys)
    a.change=nil
    let after=try await a.sync.conflicts()
    precondition(both0 == 2 && after.count == 1 && after[0].edits.count == 2 && after[0].edits.contains { $0.payload?.text == "Typed again" })
    b.shelf.live[differs]=mine
    try await both()
    // One damaged record is rebuilt from Core.
    try Data("{".utf8).write(to:b.folder.appendingPathComponent("notes/"+differs+".json"))
    b.open()
    try await both()
    let rebuilt=try await b.sync.conflicts()
    precondition(rebuilt.count == 1)
    print("Forged replies, lost Core data, old copies and damaged records passed")

    // A reset ends sync. Both texts stay as notes.
    _=try await core.send(a.id,Data(#"{"op":"reset","confirm":"reset"}"#.utf8))
    do { _=try await b.sync.sync(keys);preconditionFailure() }
    catch NoteSyncProblem.off { try await b.sync.stop() }
    precondition(Set(b.shelf.live.values).isSuperset(of:["After the copy","Typed on the old copy"]) && !NoteSync.active(b.folder))
    let ended=try await b.sync.on
    precondition(!ended)
    print("Notebook reset keeps every text")
}

// Deleted copies last 30 days from their own date on this phone. Texts nobody picked survive the end of sync.
func testNoteRetention(_ make:() async throws -> NoteSimulation) async throws {
    let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    let core=try await make(),keys=try NoteKeys(secret:NoteCode.random(32))
    let a=Phone(core,root),b=Phone(core,root)
    func both(_ rounds:Int=2) async throws { for _ in 0..<rounds { _=try await a.sync.sync(keys);_=try await b.sync.sync(keys) } }
    func pass(_ days:Int) async throws { try await core.advance(days);a.shelf.day += days;b.shelf.day += days }
    try await a.sync.start(keys,create:true) {}
    try await b.sync.start(keys,create:false) {}

    // N1. Core erased the deletion before this phone heard of it.
    let late=NoteCode.id(16)
    a.shelf.live[late]="Late"
    try await both()
    b.shelf.delete(late)
    _=try await b.sync.sync(keys)
    try await pass(31)
    _=try await b.sync.sync(keys)
    precondition(b.shelf.trash[late] == nil)
    _=try await a.sync.sync(keys)
    precondition(a.shelf.live[late] == nil && a.shelf.trash[late] == "Late","A late deletion still gets 30 days here")
    try await pass(29)
    _=try await a.sync.sync(keys)
    precondition(a.shelf.trash[late] == "Late")
    try await pass(1)
    _=try await a.sync.sync(keys)
    precondition(a.shelf.trash[late] == nil)

    // N2. Restored, edited and deleted again between two syncs.
    let again=NoteCode.id(16)
    a.shelf.live[again]="Old text"
    try await both()
    a.shelf.delete(again)
    try await both()
    try await pass(29)
    a.shelf.restore(again);a.shelf.live[again]="New text";a.shelf.delete(again)
    try await both()
    let sent=try await b.sync.replaced(keys)
    precondition(sent?.contains { $0.payload?.text == "Old text" } == true)
    try await pass(2) // The first deletion expires.
    try await both()
    precondition(a.shelf.trash[again] == "New text")
    try await pass(27)
    try await both()
    precondition(a.shelf.trash[again] == "New text")
    try await pass(1)
    try await both()
    precondition(a.shelf.trash[again] == nil)
    // Offline past 30 days: the deletion still waits here for Core, and the note stays deleted.
    let away=NoteCode.id(16)
    a.shelf.live[away]="Away"
    try await both()
    a.shelf.delete(away)
    try await pass(40)
    a.cut={ _,_ in true }
    await fails { _=try await a.sync.sync(keys) }
    a.cut=nil
    precondition(a.shelf.trash[away] == "Away")
    try await both()
    precondition(a.shelf.live[away] == nil && b.shelf.live[away] == nil && a.shelf.trash[away] == "Away")
    try await pass(30)
    try await both()
    precondition(a.shelf.trash[away] == nil && b.shelf.trash[away] == nil)
    // Settled deletions send nothing more.
    a.requests=[]
    _=try await a.sync.sync(keys)
    precondition(a.requests == ["list"],"\(a.requests)")
    print("Late, repeated and offline deletions keep each text for 30 days")

    // N3. Choices made offline, then sync ends before they reach Core.
    let edited=NoteCode.id(16),deleted=NoteCode.id(16)
    a.shelf.live[edited]="Start";a.shelf.live[deleted]="Begin"
    try await both()
    a.shelf.live[edited]="Mine";b.shelf.live[edited]="Theirs"
    a.shelf.live[deleted]="My draft";b.shelf.live[deleted]="Their draft"
    _=try await b.sync.sync(keys);_=try await a.sync.sync(keys)
    let clashes=try await a.sync.conflicts()
    precondition(Set(clashes.map(\.id)) == [edited,deleted])
    a.cut={ _,_ in true }
    for clash in clashes {
        // The deletion carries the text this phone never showed.
        if clash.id == edited { try await a.sync.resolve(clash,text:"Mine",keys) }
        else { try await a.sync.resolve(clash,text:"Their draft",delete:true,keys) }
    }
    try await a.sync.stop()
    precondition(a.shelf.live[edited] == "Mine" && a.shelf.live.values.contains("Theirs"),"\(a.shelf.live)")
    let trash=Set(a.shelf.trash.values)
    precondition(a.shelf.live[deleted] == nil && trash.isSuperset(of:["My draft","Their draft"]),"\(trash)")
    precondition(!a.shelf.live.values.contains("Their draft"),"A deleted note must not come back")
    print("Ending sync keeps texts nobody picked")
}

// The real notebook files, in a temporary folder.
func testNoteShelf(_ make:() async throws -> NoteSimulation) async throws {
    let manager=FileManager.default,before=Memo.home
    Memo.home=manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at:Memo.home);Memo.home=before }
    let core=try await make(),keys=try NoteKeys(secret:NoteCode.random(32)),shelf=MemoShelf.shared,id=NoteCode.id(8)
    let sync=NoteSync(folder:MemoShelf.syncFolder,shelf:shelf,device:"Real") { request in
        try JSONDecoder().decode(NoteSyncReply.self,from:try await core.send(id,try JSONEncoder().encode(request)))
    }
    let other=Phone(core,Memo.home.appendingPathComponent("other"))
    try await sync.start(keys,create:true) {}
    try await other.sync.start(keys,create:false) {}
    func count(_ memo:Memo) -> Int { ArchivedMemo.readable().filter { $0.note.id == memo.id }.count }

    // N1. The recording exists only here, and Core has already erased the deletion.
    let voice=Memo(text:"Spoken",fromChat:false),sound=Data([1,2,3])
    try voice.save()
    try sound.write(to:voice.audio)
    _=try await sync.sync(keys);_=try await other.sync.sync(keys)
    other.shelf.delete(NoteCode.note(voice.id))
    _=try await other.sync.sync(keys)
    try await core.advance(31)
    _=try await other.sync.sync(keys)
    _=try await sync.sync(keys);_=try await sync.sync(keys)
    let kept=ArchivedMemo.readable().filter { $0.note.id == voice.id }
    precondition(kept.count == 1 && kept[0].audio && !voice.hasAudio)
    let saved=try Data(contentsOf:kept[0].folder.appending(path:"voice.m4a"))
    precondition(saved == sound)
    let listed=try ArchivedMemo.items()
    precondition(listed.count == 1)

    // Copies expire one by one. The newest waits while Core still needs it.
    let many=Memo(text:"Many",fromChat:false),note=NoteCode.note(many.id),past=Date().addingTimeInterval(-31*86400)
    try ArchivedMemo.keep(many,deleted:past.addingTimeInterval(-60))
    try ArchivedMemo.keep(many,deleted:past)
    try shelf.expire(keeping:[note])
    precondition(count(many) == 1)
    try ArchivedMemo.keep(many)
    try shelf.expire(keeping:[])
    precondition(count(many) == 1 && count(voice) == 1)

    // N4. A new note is protected from its first save.
    var draft=shelf.create()
    draft.text="Draft"
    try draft.save()
    let name=NoteCode.note(draft.id)
    let refused=try shelf.write(name,text:"Remote",updated:1,expected:"Draft")
    precondition(!refused)
    _=try await sync.sync(keys);_=try await other.sync.sync(keys)
    other.shelf.live[name]="Remote"
    _=try await other.sync.sync(keys);_=try await sync.sync(keys)
    draft.text="Draft and more"
    try draft.save()
    _=try await sync.sync(keys)
    let clash=try await sync.conflicts()
    precondition(clash.count == 1 && Set(clash[0].edits.compactMap { $0.payload?.text }) == ["Remote","Draft and more"])
    shelf.closeAll()
    let allowed=try shelf.write(name,text:"Draft and more",updated:1,expected:"Draft and more")
    precondition(allowed)

    // N7. Only real transcripts count as chats, and a synced note never turns into one.
    precondition(Memo(text:"Q\n\niPhone\nA").isChat && Memo(text:"Q\n\nDesktop · Qwen 3.5 4B\nA").isChat && Memo(text:"Q\n\nPi · SmolLM2 360M\nA").isChat)
    precondition(!Memo(text:"Buy\n\nDesktop\nCables").isChat && !Memo(text:"Buy\n\nDesktop · oak\nCables").isChat)
    precondition(!Memo(text:"Buy\n\niPhone\nCase",fromChat:false).isChat && Memo(text:"x",fromChat:true).isChat)
    var list=Memo(text:"Buy")
    try list.save()
    _=try await sync.sync(keys)
    list.text="Buy\n\niPhone\nCase"
    try list.save()
    precondition(list.maybeChat && !shelf.local(list) && shelf.local(Memo(text:list.text)) && shelf.local(Memo(id:list.id,text:"x",fromChat:true)))
    _=try await sync.sync(keys);_=try await other.sync.sync(keys)
    precondition(other.shelf.live[NoteCode.note(list.id)] == list.text)

    // N3. Unpicked texts of a deleted note go to Recently Deleted once.
    try shelf.discard(["Unpicked","Unpicked","Buy\n\niPhone\nCase"," "]);try shelf.discard(["Unpicked"])
    precondition(ArchivedMemo.readable().filter { $0.note.text == "Unpicked" }.count == 1 && !ArchivedMemo.readable().contains { $0.note.text == list.text })
    try await sync.stop()
    print("Notebook files, recordings, new notes and chat checks passed")
}

// N5 and N6.
func testNoteRoute() async throws {
    actor Count { var tried=[String]();func add(_ address:String) { tried.append(address) } }
    let body=try JSONSerialization.jsonObject(with:JSONEncoder().encode(DesktopClient.notesProbe)) as! [String:Any]
    precondition(body["action"] as? String == "notesSync" && (body["notes"] as? [String:String]) == ["op":"status"],"Must not read lamps")
    let good=HomeRoute(),count=Count()
    for _ in 0..<200 {
        let home=try await good.address(["10.0.0.1","10.0.0.2","10.0.0.3"]) { await count.add($0);return $0 == "10.0.0.2" }
        precondition(home == "10.0.0.2")
    }
    var tried=await count.tried
    precondition(tried == ["10.0.0.1","10.0.0.2"],"One check for all requests")
    await good.failed()
    let gone=try await good.address(["10.0.0.2"]) { await count.add($0);return true }
    precondition(gone == nil)
    // An address that doesn't answer is also tried only once.
    let bad=HomeRoute(),misses=Count()
    for _ in 0..<5 { let home=try await bad.address(["10.0.0.9"]) { await misses.add($0);return false };precondition(home == nil) }
    tried=await misses.tried
    precondition(tried.count == 1)

    let now=Date(timeIntervalSince1970:1000),one=Data([1]),two=Data([2])
    var keys=RetiredKey.adding(one,to:[],now:now)
    keys=RetiredKey.adding(two,to:keys,now:now.addingTimeInterval(86400))
    keys=RetiredKey.adding(two,to:keys,now:now.addingTimeInterval(2*86400))
    precondition(keys.map(\.secret) == [one,two] && keys[1].until == now.addingTimeInterval(32*86400))
    precondition(RetiredKey.current(keys,now:now.addingTimeInterval(30*86400-1)).count == 2)
    precondition(RetiredKey.current(keys,now:now.addingTimeInterval(30*86400)).map(\.secret) == [two])
    print("Home address and old notebook key checks passed")
}

// Random edits, deletions, choices, lost requests, lost replies and relaunches on three phones.
func testNoteStorm(seed:UInt64,_ core:NoteSimulation) async throws {
    struct Steps:RandomNumberGenerator {
        var state:UInt64
        mutating func next() -> UInt64 { state=state &* 6364136223846793005 &+ 1442695040888963407;return (state >> 33) ^ (state << 31) }
    }
    var steps=Steps(state:seed)
    let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:root) }
    let keys=try NoteKeys(secret:NoteCode.random(32)),phones=(0..<3).map { _ in Phone(core,root) }
    var written=0
    for phone in phones { try await phone.sync.start(keys,create:true) {} }
    // Every text must stay reachable until someone who could see it edited, resolved or deleted it.
    var alive=Set<String>()
    var buried=[(phone:Phone,id:String,text:String)]()
    for _ in 0..<150 {
        let phone=phones.randomElement(using:&steps)!
        let known=phone.shelf.live.keys.sorted()
        written += 1
        let text="Text \(written)"
        switch Int.random(in:0..<11,using:&steps) {
        case 10:
            // Restore, type and delete again. The new text must stay in Recently Deleted.
            if let id=phone.shelf.copies.keys.sorted().randomElement(using:&steps),phone.shelf.live[id] == nil {
                buried.removeAll { $0.phone === phone && $0.id == id && $0.text == phone.shelf.trash[id] }
                phone.shelf.restore(id);phone.shelf.live[id]=text;phone.shelf.delete(id)
                buried.append((phone,id,text))
            }
        case 0:
            if known.count < 6 { phone.shelf.live[NoteCode.id(16)]=text;alive.insert(text) }
        case 1,2,3:
            if let id=known.randomElement(using:&steps) { alive.remove(phone.shelf.live[id]!);phone.shelf.live[id]=text;alive.insert(text) }
        case 4:
            let conflicts=try await phone.sync.conflicts().map(\.id)
            if let id=known.randomElement(using:&steps),!conflicts.contains(id) { alive.remove(phone.shelf.live[id]!);phone.shelf.delete(id) }
        case 5:
            if let item=try await phone.sync.conflicts().first {
                do { try await phone.sync.resolve(item,text:text,separate:Bool.random(using:&steps),keys)
                    for edit in item.edits { alive.remove(edit.payload!.text) }
                    alive.insert(text)
                } catch NoteSyncProblem.changed {}
            }
        case 6: phone.open()
        default:
            var left=Int.random(in:0..<12,using:&steps),flip=Bool.random(using:&steps)
            if flip { phone.cut={ _,after in if after { left -= 1 };return left < 0 } } else { flip=true }
            do { _=try await phone.sync.sync(keys) } catch NoteSyncProblem.later {}
            phone.cut=nil
        }
    }
    for _ in 0..<6 { for phone in phones { _=try await phone.sync.sync(keys) } }
    for item in buried where item.phone.shelf.copies[item.id]?.contains(where:{ $0.text == item.text }) != true { preconditionFailure("Lost deleted \(item.text), seed \(seed)") }
    for text in alive {
        var found=phones.contains { $0.shelf.live.values.contains(text) }
        for phone in phones where !found {
            let list=try await phone.sync.conflicts()
            found=list.contains { $0.edits.contains { $0.payload?.text == text } }
        }
        precondition(found,"Lost \(text), seed \(seed)")
    }
    for _ in 0..<12 {
        for item in try await phones[0].sync.conflicts() { try await phones[0].sync.resolve(item,text:item.edits[0].payload!.text,keys) }
        for phone in phones { _=try await phone.sync.sync(keys) }
    }
    precondition(phones.allSatisfy { $0.shelf.live == phones[0].shelf.live },"Phones differ, seed \(seed)")
    for phone in phones {
        let left=try await phone.sync.conflicts()
        precondition(left.isEmpty)
        // Nothing left to do means nothing sent.
        phone.requests=[]
        _=try await phone.sync.sync(keys)
        precondition(phone.requests == ["list"],"\(phone.requests)")
    }
}

func testNoteBackup() throws {
    let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at:folder) }
    let key=NoteCode.random(32),files=["one.json":Data("text".utf8),"damaged.json":Data([255])]
    let url=try NoteBackup.make(files,in:folder,key:key) { key }
    let restored=try NoteBackup.open(url,key:key),raw=try Data(contentsOf:url)
    precondition(restored == files && raw.range(of:Data("text".utf8)) == nil)
    precondition((try? NoteBackup.open(url,key:NoteCode.random(32))) == nil)
    // A backup that can't be read back stops everything and leaves no file behind.
    precondition((try? NoteBackup.make(files,in:folder,key:key) { NoteCode.random(32) }) == nil)
    let left=try FileManager.default.contentsOfDirectory(atPath:folder.path)
    precondition(left.count == 1)
    print("Encrypted backup checks passed")
}

func testNoteSync() throws {
    try testNoteFixtures()
    try testNoteBackup()
    let done=DispatchSemaphore(value:0)
    Task.detached {
        do {
            try await testNoteSyncing { .pretend() }
            try await testNoteRetention { .pretend() }
            try await testNoteShelf { .pretend() }
            try await testNoteRoute()
            for seed in 1...40 { try await testNoteStorm(seed:UInt64(seed),.pretend()) }
            print("Interrupted sync never lost a note")
        } catch { fatalError("\(error)") }
        done.signal()
    }
    done.wait()
}
