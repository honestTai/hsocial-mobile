import Foundation

extension AppModel {
    // MARK: - hsocial Bots (Digital Employees)

    func refreshBotsForTarget(hostId: String, viaHostId: String?) async {
        if let viaHostId {
            await runtime(viaHostId)?.refreshPeerBots(peerHostId: hostId)
        } else {
            await runtime(hostId)?.refreshBots()
        }
    }

    /// 新助理使用所在电脑上装好的智能体，不替它假定一个。
    func preferredAgent(hostId: String, viaHostId: String?) async throws -> AgentInfo {
        await ensureAgentsLoaded(hostId: hostId, viaHostId: viaHostId)
        guard let agent = agentsResponse(hostId: hostId, viaHostId: viaHostId)?.preferred else {
            throw RemoteError(code: "no_agent", message: "请先在这台设备上安装并登录一个智能体")
        }
        return agent
    }

    @discardableResult
    func createBotFromTemplate(hostId: String, viaHostId: String? = nil, templateId: String) async -> BotSummary? {
        do {
            let agent = try await preferredAgent(hostId: hostId, viaHostId: viaHostId)
            let res = try await callTarget(
                hostId: hostId,
                viaHostId: viaHostId,
                method: "bots.save",
                params: [
                    "templateId": .string(templateId),
                    "agentId": .string(agent.id),
                    "modelId": .string(agent.defaultModel),
                ],
                as: BotSaveResponse.self
            )
            await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
            Haptics.success()
            if let bot = res.bot {
                showToast(icon: "sparkles", text: "已创建个人助理「\(bot.name)」")
                return bot
            }
            return nil
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
            return nil
        }
    }

    @discardableResult
    func saveBot(hostId: String, viaHostId: String? = nil, params: [String: JSONValue], toast: String = "已保存个人助理配置") async -> BotSummary? {
        do {
            let res = try await callTarget(hostId: hostId, viaHostId: viaHostId, method: "bots.save", params: params, as: BotSaveResponse.self)
            await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
            Haptics.success()
            showToast(icon: "checkmark.circle.fill", text: toast)
            return res.bot
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
            return nil
        }
    }

    func toggleBot(hostId: String, viaHostId: String? = nil, botId: String, enabled: Bool) async {
        do {
            _ = try await callTargetRaw(hostId: hostId, viaHostId: viaHostId, method: "bots.toggle", params: ["id": .string(botId), "enabled": .bool(enabled)])
            await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
            showToast(icon: enabled ? "play.circle.fill" : "pause.circle.fill", text: enabled ? "已启用个人助理" : "已暂停个人助理")
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
        }
    }

    @discardableResult
    func deleteBot(hostId: String, viaHostId: String? = nil, botId: String) async -> Bool {
        do {
            let res = try await callTarget(hostId: hostId, viaHostId: viaHostId, method: "bots.delete", params: ["id": .string(botId)], as: OkResponse.self)
            await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
            if res.ok { showToast(icon: "trash", text: "已移除个人助理") }
            return res.ok
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
            return false
        }
    }

    func resetBotBreaker(hostId: String, viaHostId: String? = nil, botId: String) async {
        do {
            _ = try await callTargetRaw(hostId: hostId, viaHostId: viaHostId, method: "bots.resetBreaker", params: ["id": .string(botId)])
            await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
            Haptics.success()
            showToast(icon: "checkmark.shield.fill", text: "已解除风控熔断")
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
        }
    }

    func sendBotChat(
        hostId: String,
        viaHostId: String? = nil,
        botId: String,
        text: String,
        attachmentIds: [String] = [],
        targetHostId: String? = nil,
        background: Bool = false,
        agentId: String? = nil,
        modelId: String? = nil,
        effort: String? = nil
    ) async throws -> BotDispatchResponse {
        var params: [String: JSONValue] = [
            "botId": .string(botId),
            "text": .string(text),
            "background": .bool(background),
            "expectedHostId": .string(hostId),
        ]
        if !attachmentIds.isEmpty { params["attachmentIds"] = .array(attachmentIds.map(JSONValue.string)) }
        if let targetHostId, !targetHostId.isEmpty {
            params["targetHostId"] = .string(targetHostId)
        }
        if let agentId, !agentId.isEmpty {
            params["agentId"] = .string(agentId)
        }
        if let modelId {
            params["modelId"] = .string(modelId)
        }
        if let effort {
            params["effort"] = .string(effort)
        }
        let res = try await callTarget(hostId: hostId, viaHostId: viaHostId, method: "bots.chat", params: params, as: BotDispatchResponse.self, timeout: 60)
        await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
        if res.queued == true {
            showToast(icon: "clock.badge.checkmark", text: "目标电脑离线，已加入待办队列，上线自动执行")
        } else if res.mode != "main_chat" {
            Haptics.success()
            showToast(icon: "paperplane.fill", text: "已派往后台节点执行")
        }
        return res
    }

    func ensureBotMainSession(hostId: String, viaHostId: String? = nil, botId: String) async throws -> String {
        let res = try await callTarget(
            hostId: hostId,
            viaHostId: viaHostId,
            method: "bots.ensureMainSession",
            params: ["botId": .string(botId)],
            as: BotMainSessionResponse.self,
            timeout: 30
        )
        await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
        return res.sessionId
    }

    func resetBotMainChat(hostId: String, viaHostId: String? = nil, botId: String) async throws -> String {
        let res = try await callTarget(
            hostId: hostId,
            viaHostId: viaHostId,
            method: "bots.newChat",
            params: ["botId": .string(botId)],
            as: BotMainSessionResponse.self,
            timeout: 30
        )
        await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
        Haptics.success()
        showToast(icon: "arrow.counterclockwise", text: "已开启新对话，长期记忆已保留")
        return res.sessionId
    }

    func clearBotNotice(hostId: String, viaHostId: String? = nil, botId: String) async {
        _ = try? await callTargetRaw(hostId: hostId, viaHostId: viaHostId, method: "bots.clearNotice", params: ["id": .string(botId)])
        await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
    }

    func dispatchToBot(
        hostId: String,
        viaHostId: String? = nil,
        botId: String,
        prompt: String,
        targetHostId: String? = nil
    ) async throws -> BotDispatchResponse {
        var params: [String: JSONValue] = [
            "botId": .string(botId),
            "prompt": .string(prompt),
        ]
        if let targetHostId, !targetHostId.isEmpty {
            params["targetHostId"] = .string(targetHostId)
        }
        let res = try await callTarget(hostId: hostId, viaHostId: viaHostId, method: "bots.run", params: params, as: BotDispatchResponse.self, timeout: 60)
        await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
        if res.queued == true {
            showToast(icon: "clock.badge.checkmark", text: "目标电脑离线，已加入待办队列，上线自动执行")
        } else {
            Haptics.success()
            showToast(icon: "paperplane.fill", text: "已派发给个人助理执行")
        }
        return res
    }

    func handoffBot(
        hostId: String,
        viaHostId: String? = nil,
        fromBotId: String,
        toBotHandle: String,
        prompt: String,
        targetHostId: String? = nil
    ) async throws -> BotDispatchResponse {
        var params: [String: JSONValue] = [
            "fromBotId": .string(fromBotId),
            "toBotHandle": .string(toBotHandle),
            "prompt": .string(prompt),
        ]
        if let targetHostId, !targetHostId.isEmpty {
            params["targetHostId"] = .string(targetHostId)
        }
        let res = try await callTarget(hostId: hostId, viaHostId: viaHostId, method: "bots.handoff", params: params, as: BotDispatchResponse.self, timeout: 60)
        await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
        Haptics.success()
        showToast(icon: "arrow.triangle.branch", text: "已转派工单给 @\(toBotHandle)")
        return res
    }

    func addBotMemory(hostId: String, viaHostId: String? = nil, botId: String, text: String, category: String) async {
        do {
            _ = try await callTargetRaw(hostId: hostId, viaHostId: viaHostId, method: "bots.memory.add", params: [
                "botId": .string(botId),
                "text": .string(text),
                "category": .string(category),
            ])
            await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
            Haptics.success()
            showToast(icon: "brain.head.profile", text: "已写入 Bot 长期记忆")
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
        }
    }

    func deleteBotMemory(hostId: String, viaHostId: String? = nil, botId: String, memoryId: String) async {
        do {
            _ = try await callTargetRaw(hostId: hostId, viaHostId: viaHostId, method: "bots.memory.delete", params: [
                "botId": .string(botId),
                "memoryId": .string(memoryId),
            ])
            await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
        }
    }

    func toggleBotRoutine(hostId: String, viaHostId: String? = nil, botId: String, routineId: String, enabled: Bool) async {
        do {
            _ = try await callTargetRaw(hostId: hostId, viaHostId: viaHostId, method: "bots.routine.toggle", params: [
                "botId": .string(botId),
                "id": .string(routineId),
                "enabled": .bool(enabled),
            ])
            await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
        }
    }

    func deleteBotRoutine(hostId: String, viaHostId: String? = nil, botId: String, routineId: String) async {
        do {
            _ = try await callTargetRaw(hostId: hostId, viaHostId: viaHostId, method: "bots.routine.delete", params: [
                "botId": .string(botId),
                "id": .string(routineId),
            ])
            await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
            showToast(icon: "trash", text: "已删除定时任务")
        } catch {
            showToast(icon: "exclamationmark.triangle.fill", text: error.localizedDescription, isError: true)
        }
    }

    /// 审批或拒绝草稿；失败时返回错误文案（便于卡片保留待审批态并原位显示错误）。
    func resolveBotDraftError(hostId: String, viaHostId: String? = nil, draftId: String, decision: String, editedContent: String? = nil, isEmail: Bool = false) async -> String? {
        var params: [String: JSONValue] = [
            "draftId": .string(draftId),
            "decision": .string(decision),
        ]
        if let editedContent, !editedContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            params["editedContent"] = .string(editedContent)
        }
        do {
            _ = try await callTargetRaw(hostId: hostId, viaHostId: viaHostId, method: "bots.draft.resolve", params: params)
            await refreshBotsForTarget(hostId: hostId, viaHostId: viaHostId)
            Haptics.success()
            let text: String
            if isEmail {
                text = decision == "approve" ? "邮件已发送" : "已放弃发送"
            } else {
                text = decision == "approve" ? "已批准该草稿" : "已驳回该草稿"
            }
            showToast(icon: decision == "approve" ? "checkmark.circle.fill" : "xmark.circle.fill", text: text)
            return nil
        } catch {
            let msg = error.localizedDescription
            showToast(icon: "exclamationmark.triangle.fill", text: msg, isError: true)
            return msg
        }
    }

    @discardableResult
    func resolveBotDraft(hostId: String, viaHostId: String? = nil, draftId: String, decision: String, editedContent: String? = nil, isEmail: Bool = false) async -> Bool {
        await resolveBotDraftError(hostId: hostId, viaHostId: viaHostId, draftId: draftId, decision: decision, editedContent: editedContent, isEmail: isEmail) == nil
    }
}
