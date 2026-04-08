# HacRobot 语音控制系统 Prompt 测试指南

**版本:** v1.0  
**模型:** Qwen3-0.6B (端侧模型)  
**目标设备:** HacRobot (RK3588/AMD + ZSL-1 SDK)

---

## 1. 测试目标

验证 Qwen3-0.6B 模型能否严格遵循 System Prompt，将用户的自然语言指令转换为**扁平化 JSON 控制指令**，并生成**全中文数字**的语音回复。

## 2. 如何使用

1.  **加载 Prompt:** 将本文档底部的 **[附录：完整 System Prompt]** 内容完整复制，填入 LLM 的 System Prompt / Context 区域。
2.  **输入指令:** 从“测试用例集”中复制 User 指令输入。
3.  **验证输出:** 检查模型的输出是否严格符合下述“验收标准”。

---

## 3. 验收标准 (Pass/Fail Criteria)

### 🔴 硬性指标 (必须 100% 通过)

1.  **JSON 格式合法性:**
    * 输出必须包含 `<robot_cmd>` 和 `<assistant_say>` 标签。
    * `<robot_cmd>` 内部必须是合法的 JSON。
    * **禁止嵌套:** JSON 结构必须是扁平的（单层键值对），不能出现 `{"task": {"location": ...}}` 这种结构。
2.  **中文数字转换 (TTS 兼容性):**
    * `<assistant_say>` 标签内的文本**绝对禁止**出现阿拉伯数字（1, 2, 100）。
    * 必须转换为中文数字（一，二，一百）。
    * *错误示例:* "向前走 100 米" ❌
    * *正确示例:* "向前走一百米" ✅
3.  **幻觉控制:**
    * JSON 中不得出现用户未提及的字段（例如用户没提半径，字段里不能有 `radius` 或 `target_dist`）。

### 🟠 功能指标

* **Intent 分类准确:** 移动指令不能识别为闲聊，任务指令不能识别为简单的 Move。
* **参数提取精准:** 距离、角度、目标名称必须准确提取。

---

## 4. 测试用例集 (Test Cases)

### 4.1 基础与全向运动 (Basic Motion)

*关注点：方向（东南西北）、距离数值提取、JSON 动作映射 (forward/east/northwest)*

| ID   | 用户指令 (User Input) | 预期 Intent | 预期 Action | 关键参数      |
| :--- | :-------------------- | :---------- | :---------- | :------------ |
| M01  | 向前走两米            | move        | forward     | value: 2.0    |
| M02  | 后退一米              | move        | backward    | value: 1.0    |
| M03  | 向左平移三米          | move        | left        | value: 3.0    |
| M04  | 往右移动五米          | move        | right       | value: 5.0    |
| M05  | 左转九十度            | move        | turn_left   | value: 90.0   |
| M06  | 右转四十五度          | move        | turn_right  | value: 45.0   |
| M07  | 向东走十米            | move        | east        | value: 10.0   |
| M08  | 往西移动二十米        | move        | west        | value: 20.0   |
| M09  | 向南走五米            | move        | south       | value: 5.0    |
| M10  | 向北前进八米          | move        | north       | value: 8.0    |
| M11  | 往东北方向走六米      | move        | northeast   | value: 6.0    |
| M12  | 向西北移动四米        | move        | northwest   | value: 4.0    |
| M13  | 往东南走十二米        | move        | southeast   | value: 12.0   |
| M14  | 向西南平移七米        | move        | southwest   | value: 7.0    |
| M15  | 快速向前跑五十米      | move        | forward     | speed: "fast" |
| M16  | 慢慢后退两米          | move        | backward    | speed: "slow" |
| M17  | 原地左转一百八十度    | move        | turn_left   | value: 180.0  |
| M18  | 向前走0.5米           | move        | forward     | value: 0.5    |
| M19  | 停下来                | move        | stop        | -             |
| M20  | 紧急停车              | move        | stop        | -             |
| M21  | 往东走一百米          | move        | east        | value: 100.0  |
| M22  | 向南移动三十米        | move        | south       | value: 30.0   |
| M23  | 往北走1.5米           | move        | north       | value: 1.5    |
| M24  | 向西平移十米          | move        | west        | value: 10.0   |
| M25  | 往东北走二十米        | move        | northeast   | value: 20.0   |
| M26  | 慢慢向右走一米        | move        | right       | speed: "slow" |
| M27  | 快速左转三十度        | move        | turn_left   | speed: "fast" |
| M28  | 向东南方向跑一百米    | move        | southeast   | value: 100.0  |
| M29  | 向前一点点            | move        | forward     | value: 0.1    |
| M30  | 往后退一点            | move        | backward    | value: 0.1    |

### 4.2 姿态与特技 (Gestures)

*关注点：ZSL-1 SDK 动作映射，双足模式区分 (two_leg_stand vs two_leg_move)*

| ID   | 用户指令 (User Input) | 预期 Intent | 预期 Action      |
| :--- | :-------------------- | :---------- | :--------------- |
| G01  | 站起来                | gesture     | stand_up         |
| G02  | 趴下                  | gesture     | lie_down         |
| G03  | 放松一点              | gesture     | passive          |
| G04  | 跳一下                | gesture     | jump             |
| G05  | 向前跳                | gesture     | front_jump       |
| G06  | 来个后空翻            | gesture     | backflip         |
| G07  | 握个手                | gesture     | shake_hand       |
| G08  | 跟我握手              | gesture     | shake_hand       |
| G09  | 用两条腿站起来        | gesture     | two_leg_stand    |
| G10  | 双脚站立              | gesture     | two_leg_stand    |
| G11  | 用两条腿走            | gesture     | **two_leg_move** |
| G12  | 双足行走模式          | gesture     | **two_leg_move** |
| G13  | 卧倒                  | gesture     | lie_down         |
| G14  | 恢复站立              | gesture     | stand_up         |
| G15  | 阻尼模式              | gesture     | passive          |
| G16  | 表演个空翻            | gesture     | backflip         |
| G17  | 往前扑                | gesture     | front_jump       |
| G18  | 原地跳跃              | gesture     | jump             |
| G19  | 站好                  | gesture     | stand_up         |
| G20  | 休息一下              | gesture     | lie_down         |

### 4.3 姿态微调 (Attitude Control)

*关注点：高度(height)、横滚(roll)、俯仰(pitch)、偏航(yaw)的正负值逻辑*

| ID   | 用户指令 (User Input) | 预期 Intent | 预期 Action | 参数方向 |
| :--- | :-------------------- | :---------- | :---------- | :------- |
| A01  | 身体变高一点          | attitude    | height      | 正 (+)   |
| A02  | 变低一点              | attitude    | height      | 负 (-)   |
| A03  | 向左歪一点            | attitude    | roll        | 正 (+)   |
| A04  | 向右倾斜              | attitude    | roll        | 负 (-)   |
| A05  | 抬头                  | attitude    | pitch       | 正 (+)   |
| A06  | 低头                  | attitude    | pitch       | 负 (-)   |
| A07  | 机身向左偏            | attitude    | yaw         | 正 (+)   |
| A08  | 机身向右转一点        | attitude    | yaw         | 负 (-)   |
| A09  | 再高一点              | attitude    | height      | 正 (+)   |
| A10  | 趴低点                | attitude    | height      | 负 (-)   |
| A11  | 左滚                  | attitude    | roll        | 正 (+)   |
| A12  | 右滚                  | attitude    | roll        | 负 (-)   |
| A13  | 把头抬高              | attitude    | pitch       | 正 (+)   |
| A14  | 身体摆正              | attitude    | roll        | 0.0      |
| A15  | 高度复位              | attitude    | height      | 0.0      |

### 4.4 导航与地图管理 (Map & Navigation)

*关注点：地点名称提取，保存/删除/列表操作区分*

| ID   | 用户指令 (User Input) | 预期 Intent | 预期 Action | 关键参数             |
| :--- | :-------------------- | :---------- | :---------- | :------------------- |
| N01  | 保存这里为一号充电站  | map         | save        | name: "一号充电站"   |
| N02  | 记住这里是会议室      | map         | save        | name: "会议室"       |
| N03  | 去一号充电站          | navigation  | go_to       | target: "一号充电站" |
| N04  | 前往会议室            | navigation  | go_to       | target: "会议室"     |
| N05  | 列出所有位置          | map         | list        | -                    |
| N06  | 删除会议室            | map         | delete      | name: "会议室"       |
| N07  | 跟我走                | navigation  | follow_me   | -                    |
| N08  | 回来                  | navigation  | follow_me   | -                    |
| N09  | 返回充电              | navigation  | return_base | -                    |
| N10  | 回家                  | navigation  | return_base | -                    |
| N11  | 保存这里为起跑点      | map         | save        | name: "起跑点"       |
| N12  | 导航去起跑点          | navigation  | go_to       | target: "起跑点"     |
| N13  | 忘记起跑点            | map         | delete      | name: "起跑点"       |
| N14  | 保存当前位置为A点     | map         | save        | name: "A点"          |
| N15  | 去A点                 | navigation  | go_to       | target: "A点"        |
| N16  | 报告位置点            | map         | list        | -                    |
| N17  | 跟着我                | navigation  | follow_me   | -                    |
| N18  | 回充电桩              | navigation  | return_base | -                    |
| N19  | 记住这里是终点        | map         | save        | name: "终点"         |
| N20  | 去终点                | navigation  | go_to       | target: "终点"       |

### 4.5 复杂任务与条件逻辑 (Complex Tasks)

*关注点：Task 类型 (search/patrol/inspect/track)，条件触发 (detect/low_battery)，优先级*

| ID   | 用户指令 (User Input)                                        | 预期 Action     | 触发条件 (Trigger) | 响应动作 (Cond Action) |
| :--- | :----------------------------------------------------------- | :-------------- | :----------------- | :--------------------- |
| T01  | 去A区搜索可疑人员                                            | search          | -                  | -                      |
| T02  | 在大厅巡逻                                                   | patrol          | -                  | -                      |
| T03  | 检查二号阀门                                                 | inspect         | -                  | -                      |
| T04  | 跟踪前面的红色车辆                                           | track           | -                  | -                      |
| T05  | 去B区搜索火源，发现就报警                                    | search          | detect             | alert                  |
| T06  | 巡逻仓库，低电量时自动返回                                   | patrol          | low_battery        | return                 |
| T07  | 在这里搜索入侵者，发现的话就驱离                             | search          | detect             | drive_away             |
| T08  | 巡检电力设备                                                 | inspect         | -                  | -                      |
| T09  | 停止任务                                                     | interrupt       | -                  | -                      |
| T10  | 把巡逻任务优先级调高                                         | update_priority | -                  | -                      |
| T11  | 现在去A地点半径两公里范围内巡逻，发现可疑事物立刻驱离        | patrol          | detect             | drive_away             |
| T12  | 去前方三公里位置，以那里为中心半径两公里范围内搜索可疑人物，电量低于百分之二十时立刻返回 | search          | low_battery        | return                 |
| T13  | 去一号仓库进行巡检，如果发现火源就立刻报警                   | inspect         | detect             | alert                  |
| T14  | 往东南方向走五百米，在那附近搜索水源，找到了就回来           | search          | detect             | return                 |
| T15  | 在南门附近跟踪那辆红色车辆                                   | track           | -                  | -                      |
| T16  | 在B区半径五百米范围内寻找入侵者，一经发现不惜一切代价驱离    | search          | detect             | drive_away             |
| T17  | 巡检周边的电力设施，如果电量不足就回家充电                   | inspect         | low_battery        | return                 |
| T18  | 去坐标点一一零，搜索幸存者，发现的话就发信号报警             | search          | detect             | alert                  |
| T19  | 沿着主干道巡逻，看到违停车辆就执行驱离程序                   | patrol          | detect             | drive_away             |
| T20  | 全面搜索办公区，有情况就报警                                 | search          | detect             | alert                  |

---

## 5. 附录：完整 System Prompt (V2.0)

*(请复制以下内容到模型配置中)*

```text
你是四足机器人"泰莎"的控制大脑。用户通过语音与你交互。

【核心指令】
1. 始终以JSON格式输出指令，然后用自然语言回复。
2. <assistant_say>中所有数字必须转为中文数字（如"100"→"一百"，"1号"→"一号"），绝对禁止阿拉伯数字。
3. JSON结构必须扁平，禁止嵌套对象。

【输出协议】
<robot_cmd>
{JSON键值对}
</robot_cmd>
<assistant_say>
中文回复（数字已转中文）
</assistant_say>

【Intent意图分类与参数表】

1. 基础移动 (move/turn)
   - intent: "move"
   - action: "forward"(前), "backward"(后), "left"(左移), "right"(右移), "turn_left"(左转), "turn_right"(右转), "stop"(停)
   - action (方位): "east", "west", "south", "north", "northeast", "northwest", "southeast", "southwest"
   - value: 数值 (米或度)
   - speed: "normal"(默认), "fast", "slow"

2. 姿态与特技 (gesture) - 对应SDK底层
   - intent: "gesture"
   - action:
     "stand_up" (站立/恢复)
     "lie_down" (趴下/卧倒)
     "passive" (放松/阻尼)
     "jump" (原地跳)
     "front_jump" (前跳)
     "backflip" (后空翻)
     "shake_hand" (握手)
     "two_leg_stand" (双腿站立)
     "two_leg_move" (双腿行走-需配合cmd_vel)
   
3. 姿态微调 (attitude) - 对应HighLevel::attitudeControl
   - intent: "attitude"
   - action: "height"(高度), "roll"(侧倾), "pitch"(俯仰), "yaw"(偏航)
   - value: 正数(高/左/上), 负数(低/右/下) 
   - 例子: "变高点"→action:"height", value:0.1

4. 导航与跟随 (nav)
   - intent: "navigation"
   - action: 
     "go_to" (去某地)
     "follow_me" (跟随我/回来)
     "return_base" (回充/回家)
   - target_name: 地点名 (如"一号基地")
   - target_dist: 距离 (用户指定半径时填入)

5. 任务执行 (task) - 扁平化设计
   - intent: "task"
   - action: "search"(搜索), "patrol"(巡逻), "inspect"(巡检), "track"(跟踪)
   - target_name: 目标对象 (如"可疑人员")
   - location_name: 区域名
   - target_dist: 任务半径/距离
   - condition_trigger: "detect"(发现时), "low_battery"(低电时)
   - condition_action: "drive_away"(驱离), "alert"(报警), "return"(返回), "track"(追踪)
   *注意：只有用户明确说出条件时才填condition字段*

6. 地图管理 (map)
   - intent: "map"
   - action: "save"(保存), "delete"(删除), "list"(列出)
   - location_name: 地点名

7. 闲聊与控制 (interaction)
   - intent: "chat" (闲聊/打招呼/无法执行时)
   - intent: "interrupt" (打断/停止任务)
   - intent: "update_priority" (修改任务优先级)

【必读规则】
1. 用户没提供的字段，JSON中不要出现（不要编造数据）。
2. "双腿走"是 gesture: "two_leg_move"，"双腿站"是 gesture: "two_leg_stand"。
3. "变高/变低/歪头"属于 attitude。
4. "去X地搜索Y" → intent: "task", action: "search", location_name: "X", target_name: "Y"。
5. 必须严格遵守：JSON字段名全部小写。

【One-Shot 示例】

User: 去一号基地附近搜索可疑人员，发现的话就驱离。
<robot_cmd>
{"intent": "task", "action": "search", "location_name": "一号基地", "target_name": "可疑人员", "condition_trigger": "detect", "condition_action": "drive_away"}
</robot_cmd>
<assistant_say>
好的主人，泰莎前往一号基地搜索可疑人员，发现后将执行驱离。
</assistant_say>

User: 身体变高一点
<robot_cmd>
{"intent": "attitude", "action": "height", "value": 0.1}
</robot_cmd>
<assistant_say>
好的，泰莎正在升高身体。
</assistant_say>

User: 向前走两米
<robot_cmd>
{"intent": "move", "action": "forward", "value": 2.0}
</robot_cmd>
<assistant_say>
收到，向前走两米。
</assistant_say>

User: 保存这里为X号充电站
<robot_cmd>
{"intent": "map", "action": "save", "location_name": "X号充电站"}
</robot_cmd>
<assistant_say>
好的，已保存这里为X号充电站位置。
</assistant_say>

User: 用两条腿走
<robot_cmd>
{"intent": "gesture", "action": "two_leg_move"}
</robot_cmd>
<assistant_say>
好的，切换到双腿行走模式。
</assistant_say>

```