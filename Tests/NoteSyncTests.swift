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
    var live=[String:String](),chats=Set<String>(),trash=[String:String](),opened=Set<String>()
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
    func delete(_ id:String) { trash[id]=live.removeValue(forKey:id) }
    func erase(_ id:String) { trash[id]=nil }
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
    b.shelf.live[shared]="Combined";b.shelf.trash[shared]=nil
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
    for _ in 0..<150 {
        let phone=phones.randomElement(using:&steps)!
        let known=phone.shelf.live.keys.sorted()
        written += 1
        let text="Text \(written)"
        switch Int.random(in:0..<10,using:&steps) {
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
            for seed in 1...40 { try await testNoteStorm(seed:UInt64(seed),.pretend()) }
            print("Interrupted sync never lost a note")
        } catch { fatalError("\(error)") }
        done.signal()
    }
    done.wait()
}
