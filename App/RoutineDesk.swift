import SwiftUI

struct RoutineDesk: View {
    @State private var state:ScheduleReply?
    @State private var draft=CoreRoutine()
    @State private var notice=""
    @State private var busy=false
    @State private var editing=false
    @State private var confirm:ScheduleRequest?
    @State private var zone=""
    @State private var lat=""
    @State private var lon=""
    @State private var preview=""
    private var options:ScheduleReply.Options? {state?.options}

    var body: some View {
        Form {
            Section {
                if busy { ProgressView("Contacting Atlas Core") }
                if !notice.isEmpty { Text(notice).foregroundStyle(Color.amber) }
                ForEach(state?.status.warnings ?? [],id:\.self) { Text($0).foregroundStyle(Color.amber) }
                if !editing { Button("Refresh") { send(.init(op:"list")) } }
            }
            if let state {
                if editing { editor } else {
                    Section("On Atlas Core") {
                        Button("New automation") { edit(CoreRoutine()) }
                        ForEach(state.items) { item in
                            VStack(alignment:.leading,spacing:10) {
                                Button(item.name) { edit(item) }
                                Text((item.enabled ? "Enabled" : "Paused") + (item.dryRun ? " · Test only" : " · Live"))
                                if let next=item.next { Text("Next " + local(next)).font(.footnote) }
                                HStack {
                                    Button(item.enabled ? "Pause" : "Resume") {
                                        let request=ScheduleRequest(op:"enable",id:item.id,enabled:!item.enabled)
                                        if !item.enabled && !item.dryRun {confirm=request} else {send(request)}
                                    }
                                    Spacer()
                                    Button("Delete",role:.destructive) {confirm = .init(op:"delete",id:item.id)}
                                }
                            }.buttonStyle(.borderless)
                        }
                    }
                    Section("Time & sun") {
                        TextField("IANA time zone",text:$zone).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Use this phone’s time zone") { zone=TimeZone.current.identifier }
                        TextField("Latitude",text:$lat)
                        TextField("Longitude",text:$lon)
                        Text("For sunrise and sunset enter approximate coordinates. Changes affect all schedules.").font(.footnote)
                        Button("Update schedule location") {
                            lat=lat.trimmingCharacters(in:.whitespacesAndNewlines)
                            lon=lon.trimmingCharacters(in:.whitespacesAndNewlines)
                            zone=zone.trimmingCharacters(in:.whitespacesAndNewlines)
                            guard (lat.isEmpty && lon.isEmpty) || (Double(lat)?.isFinite == true && Double(lon)?.isFinite == true) else {
                                notice="Enter both coordinates as decimal numbers."
                                return
                            }
                            confirm = .init(op:"settings",settings:.init(timeZone:zone,latitude:Double(lat),longitude:Double(lon)))
                        }
                    }
                    Section("History") {
                        if state.history.isEmpty { Text("No runs recorded.") }
                        ForEach(state.history) { row in
                            VStack(alignment:.leading) {
                                Text(row.name + " · " + (row.outcome=="dryRun" ? "Test only" : row.outcome.capitalized)).bold()
                                Text(row.detail)
                                Text(local(row.at)).font(.footnote)
                            }
                        }
                    }
                }
            }
        }.disabled(busy)
        .scrollContentBackground(.hidden).background(Color.midnight).navigationTitle("Automations")
        .onChange(of:draft) { _,_ in preview="" }
        .onAppear { if state==nil {send(.init(op:"list"))} }
        .alert("Confirm change on Atlas Core",isPresented:Binding(get:{confirm != nil},set:{if !$0 {confirm=nil}}),presenting:confirm) { request in
            Button("Confirm",role:request.op=="delete" ? .destructive : nil) { send(request) }
            Button("Cancel",role:.cancel) {}
        } message: { request in Text(request.op=="settings" ? "Recalculate all time and sun schedules using this location and time zone?" : request.op=="delete" ? "Delete this automation?" : "Live routines can operate devices while your phone is off.") }
    }

    @ViewBuilder private var editor:some View {
        Section("Routine") {
            TextField("Name",text:$draft.name)
            Toggle("Enabled",isOn:$draft.enabled)
            Toggle("Test only",isOn:$draft.dryRun)
            Text("Tests write history without touching devices. Live schedules may run up to ten minutes late.").font(.footnote)
        }
        Section("When") {
            Picker("Trigger",selection:Binding(get:{draft.trigger.kind},set:{ kind in
                switch kind {
                case "time":draft.trigger=CoreRoutine().trigger
                case "sun":draft.trigger = .init(kind:kind,event:"sunset",offset:0,days:Array(1...7))
                default:draft.trigger = .init(kind:kind,device:options?.devices.first?.id,to:"ok",minutes:0)
                }
            })) {
                Text("Time").tag("time")
                Text("Sun").tag("sun")
                Text("Device status").tag("device")
            }
            if draft.trigger.kind=="device" {
                Picker("Device",selection:$draft.trigger.device) {
                    ForEach(options?.devices ?? []) { Text($0.label).tag(Optional($0.id)) }
                }
                Picker("Changes from",selection:$draft.trigger.from) {
                    Text("Any state").tag(String?.none)
                    states
                }
                Picker("Changes to",selection:$draft.trigger.to) {states}
                Stepper("Hold for \(draft.trigger.minutes ?? 0) min",value:value($draft.trigger.minutes,0),in:0...60)
                Text("Watch confirms changes over several minutes. Sleep can also mean unreachable.").font(.footnote)
            } else {
                if draft.trigger.kind=="time" {
                    DatePicker("Time",selection:wallTime,displayedComponents:.hourAndMinute).environment(\.timeZone,TimeZone(secondsFromGMT:0)!)
                } else {
                    Picker("Sun",selection:value($draft.trigger.event,"sunset")) {
                        Text("Sunrise").tag("sunrise")
                        Text("Sunset").tag("sunset")
                    }
                    Stepper("Offset \(draft.trigger.offset ?? 0) min",value:value($draft.trigger.offset,0),in:-180...180)
                }
                ForEach(1...7,id:\.self) { day in
                    Toggle(Calendar.current.weekdaySymbols[day%7],isOn:Binding(get:{draft.trigger.days?.contains(day)==true},set:{on in
                        var days=Set(draft.trigger.days ?? [])
                        if on { days.insert(day) } else { days.remove(day) }
                        draft.trigger.days=days.sorted()
                    }))
                }
            }
        }
        actionSection
        Section("Check & save") {
            if !notice.isEmpty { Text(notice).foregroundStyle(Color.amber) }
            if let latest=state?.items.first(where:{$0.id==draft.id}), latest.revision != draft.revision {
                Button("Discard draft and load latest version",role:.destructive) {edit(latest)}
            }
            if !preview.isEmpty { Text("Last test · "+preview) }
            Button("Test without running") {send(.init(op:"preview",item:draft))}
            Button("Save automation") {
                let request=ScheduleRequest(op:"save",item:draft)
                if !draft.dryRun && draft.enabled {confirm=request} else {send(request)}
            }
            Button("Cancel",role:.cancel) {editing=false;notice=""}
        }
    }

    private var states:some View {
        ForEach(["ok","sleep","offline","warning"],id:\.self) { Text($0.capitalized).tag(Optional($0)) }
    }

    private var actionSection:some View {
        Section("Do") {
            Picker("Action",selection:Binding(get:{draft.action.kind},set:{kind in
                switch kind {
                case "scene":draft.action = .init(kind:kind,recipe:options?.scenes.first?.id)
                case "show":draft.action = .init(kind:kind,seconds:2,show:options?.shows.first)
                case "lights":draft.action = .init(kind:kind,power:true)
                case "tv":draft.action = .init(kind:kind,command:"wake")
                default:draft.action = .init(kind:kind)
                }
            })) {
                Text("All lights").tag("lights")
                Text("Scene").tag("scene")
                Text("Show").tag("show")
                Text("TV").tag("tv")
                Text("Wake PC").tag("wakePC")
            }
            switch draft.action.kind {
            case "lights":Toggle("Turn lights on",isOn:value($draft.action.power,true))
            case "scene":Picker("Scene",selection:$draft.action.recipe) {
                ForEach(options?.scenes ?? []) {Text($0.name).tag(Optional($0.id))}
            }
            case "show":
                Picker("Show",selection:$draft.action.show) {
                    ForEach(options?.shows ?? [],id:\.self) { Text($0).tag(Optional($0)) }
                }
                Stepper("Step every \(draft.action.seconds ?? 2) s",value:value($draft.action.seconds,2),in:1...10)
            case "tv":Picker("TV command",selection:$draft.action.command) {
                ForEach(options?.tv ?? [],id:\.self) {Text($0).tag(Optional($0))}
            }
            default:Text("Wake requests can’t guarantee the computer starts.")
            }
        }
    }

    private var wallTime:Binding<Date> {
        var calendar=Calendar(identifier:.gregorian)
        calendar.timeZone=TimeZone(secondsFromGMT:0)!
        return Binding(get:{
            let parts=(draft.trigger.time ?? "08:00").split(separator:":").compactMap {Int($0)}
            guard parts.count==2 else {return Date()}
            return calendar.date(from:DateComponents(year:2001,month:1,day:1,hour:parts[0],minute:parts[1])) ?? Date()
        },set:{date in
            draft.trigger.time=String(format:"%02d:%02d",calendar.component(.hour,from:date),calendar.component(.minute,from:date))
        })
    }
    private func value<T>(_ field:Binding<T?>,_ fallback:T)->Binding<T>{
        Binding(get:{field.wrappedValue ?? fallback},set:{field.wrappedValue=$0})
    }
    private func edit(_ item:CoreRoutine){
        draft=item
        draft.next=nil
        editing=true
        notice=""
        preview=""
    }
    private func local(_ raw:String)->String{
        guard let date=DesktopState.Report.time(raw) else {return raw}
        let format=DateFormatter()
        format.dateStyle = .medium
        format.timeStyle = .short
        guard let tz=TimeZone(identifier:state?.settings?.timeZone ?? "UTC") else {return raw}
        format.timeZone=tz
        return format.string(from:date)+" "+(state?.settings?.timeZone ?? "UTC")
    }
    private func send(_ request:ScheduleRequest){
        guard !busy else{return}
        guard let host=DesktopClient.coreHost,let key=DesktopClient.savedKey(for:host) else {notice="Pair Atlas Core first.";return}
        busy=true
        Task { @MainActor in
            defer {busy=false}
            do {
                let reply=try await DesktopClient.send(.init(action:"automations",automation:request),host:host,key:key,allowFallback:false)
                guard reply.isCore,let result=reply.automation else {throw LinkError.response}
                notice=result.message
                if result.settings != nil {state=result}
                guard result.ok else {return}
                if let p=result.preview {preview=p.summary+" "+p.next.map(local).joined(separator:", ")}
                if request.op=="save" {editing=false}
                if let place=result.settings {
                    zone=place.timeZone
                    lat=place.latitude.map {String($0)} ?? ""
                    lon=place.longitude.map {String($0)} ?? ""
                }
            } catch {notice="Unable to verify this request. Check Core and refresh before retrying."}
        }
    }
}
