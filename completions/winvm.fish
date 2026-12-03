# fish completion for winvm
# Install: cp completions/winvm.fish ~/.config/fish/completions/winvm.fish
#     or: sudo cp completions/winvm.fish /usr/share/fish/vendor_completions.d/winvm.fish
#     or: winvm completion fish | source

function __winvm_instances
    set -l base (test -n "$WINVM_DIR"; and echo "$WINVM_DIR/instances"; or echo "$HOME/.local/share/winvm/instances")
    if test -d "$base"
        for f in "$base"/*/meta.env
            test -f "$f"; or continue
            basename (dirname "$f")
        end
    end
end

# no file completion by default
complete -c winvm -f

# top-level commands
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "create" -d "创建/配置虚拟机"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "snapshot" -d "固化黄金镜像"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "clone" -d "从黄金镜像克隆"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "master" -d "查看黄金镜像"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "list" -d "列出实例"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "launch" -d "启动并RDP登录"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "add-user" -d "创建用户"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "stop" -d "停止实例"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "status" -d "查看状态"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "remove" -d "删除实例"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "set-mode" -d "切换网络模式"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "resize" -d "扩容磁盘"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "edit" -d "编辑meta.env"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "rules" -d "重建lan转发规则"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "completion" -d "生成补全脚本"
complete -c winvm -n "not __fish_seen_subcommand_from create snapshot clone master list launch add-user user-add stop status remove set-mode resize edit rules completion help" \
    -a "help" -d "显示帮助"

# subcommand args
complete -c winvm -n "__fish_seen_subcommand_from snapshot stop status remove" -a "(__winvm_instances)" -d "instance"
complete -c winvm -n "__fish_seen_subcommand_from launch" -a "(__winvm_instances)"
complete -c winvm -n "__fish_seen_subcommand_from add-user; and not __fish_seen_subcommand_from __winvm_instances" -a "(__winvm_instances)" 
complete -c winvm -n "__fish_seen_subcommand_from set-mode" -a "(__winvm_instances)"
complete -c winvm -n "__fish_seen_subcommand_from resize" -a "(__winvm_instances)"
complete -c winvm -n "__fish_seen_subcommand_from set-mode; and test (count (commandline -opc)) -eq 3" -a "nat bridge lan"

# options
complete -c winvm -n "__fish_seen_subcommand_from create clone" -l nat -d "仅本机"
complete -c winvm -n "__fish_seen_subcommand_from create clone" -l bridge -d "macvlan桥接"
complete -c winvm -n "__fish_seen_subcommand_from create clone" -l lan -d "专属DHCP前置网关"

complete -c winvm -n "__fish_seen_subcommand_from launch" -l clean -d "清空磁盘重装"
complete -c winvm -n "__fish_seen_subcommand_from launch" -l keep-alive -d "保持运行"
complete -c winvm -n "__fish_seen_subcommand_from launch" -s k -d "保持运行"
complete -c winvm -n "__fish_seen_subcommand_from launch" -l nat -d "覆盖为nat"
complete -c winvm -n "__fish_seen_subcommand_from launch" -l bridge -d "覆盖为bridge"
complete -c winvm -n "__fish_seen_subcommand_from launch" -l lan -d "覆盖为lan"
complete -c winvm -n "__fish_seen_subcommand_from launch" -l user -s u -d "用户名[:密码]" -r
complete -c winvm -n "__fish_seen_subcommand_from launch" -l password -s p -d "密码" -r

complete -c winvm -n "__fish_seen_subcommand_from add-user" -l admin -d "加入Administrators"
complete -c winvm -n "__fish_seen_subcommand_from add-user" -l as -s A -d "管理员" -r
complete -c winvm -n "__fish_seen_subcommand_from add-user" -l as-pass -d "管理员密码" -r
complete -c winvm -n "__fish_seen_subcommand_from add-user" -l password -s p -d "新用户密码" -r

complete -c winvm -n "__fish_seen_subcommand_from edit" -a "meta" -d "编辑meta.env"
complete -c winvm -n "__fish_seen_subcommand_from edit; and __fish_seen_subcommand_from meta" -a "(__winvm_instances)"

complete -c winvm -n "__fish_seen_subcommand_from completion" -a "bash zsh fish"
