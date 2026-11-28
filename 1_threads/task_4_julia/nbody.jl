# $&* julia -t 4 nbody.jl 4 1000 0.01

using Base.Threads

const G = 1.0
const EPSILON = 0.1

function compute_accelerations!(a, r, m, N)
    @threads for i in 1:N
        ax, ay, az = 0.0, 0.0, 0.0
        for j in 1:N
            if i != j
                dx = r[j][1] - r[i][1]
                dy = r[j][2] - r[i][2]
                dz = r[j][3] - r[i][3]

                dist_sq = dx*dx + dy*dy + dz*dz + EPSILON*EPSILON
                dist_cube = dist_sq^1.5

                force = G * m[j] / dist_cube
                ax += force * dx
                ay += force * dy
                az += force * dz
            end
        end
        a[i] = (ax, ay, az)
    end
end

function total_energy(r, v, m)
    kinetic = sum(m[i] * sum(abs2, v[i]) / 2 for i in eachindex(m))
    potential = 0.0
    for i in eachindex(m), j in (i + 1):length(m)
        distance_sq = sum(abs2, r[i] .- r[j])
        potential -= G * m[i] * m[j] / sqrt(distance_sq + EPSILON^2)
    end
    return kinetic + potential
end

function main()
    N = parse(Int, ARGS[1])
    steps = parse(Int, ARGS[2])
    dt = parse(Float64, ARGS[3])

    # Initialize positions, velocities, masses (circular configuration)
    r = [(cos(2π*i/N), sin(2π*i/N), 0.0) for i in 0:N-1]
    v = [(-sin(2π*i/N), cos(2π*i/N), 0.0) for i in 0:N-1]
    m = [1.0 for _ in 1:N]
    a = [(0.0, 0.0, 0.0) for _ in 1:N]

    println("Bodies: $N")
    println("Steps: $steps")
    println("Threads: $(nthreads())")

    println("Initial energy: ", total_energy(r, v, m))
    t_start = time()

    # Symplectic Euler integration
    for step in 1:steps
        # Compute all accelerations based on current positions
        compute_accelerations!(a, r, m, N)

        # Update velocities and positions
        for i in 1:N
            v[i] = (v[i][1] + dt * a[i][1],
                    v[i][2] + dt * a[i][2],
                    v[i][3] + dt * a[i][3])
            r[i] = (r[i][1] + dt * v[i][1],
                    r[i][2] + dt * v[i][2],
                    r[i][3] + dt * v[i][3])
        end
    end

    t_end = time()

    println("Time: $(round(t_end - t_start, digits=6))s")
    println("Final positions:")
    for i in 1:N
        println("  Body $(i-1): ($(round(r[i][1], digits=2)), $(round(r[i][2], digits=2)), $(round(r[i][3], digits=2)))")
    end
    println("Final velocities:")
    for i in 1:N
        println("  Body $(i-1): ", v[i])
    end
    println("Final energy: ", total_energy(r, v, m))
end

main()
